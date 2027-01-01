//! `linux_kernel`: a Linux kernel that castor compiles in a container for an ISO image or a disk image. The function
//! returns what to compile, and `castor build` compiles it.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../limits.zig");
const Mistake = @import("../mistake.zig").Mistake;
const has_pem_text = @import("../secret_names.zig").has_pem_text;
const oci = @import("oci");
const recipe = @import("recipe.zig");

const Error = alondra.Error;
const Options = alondra.Dict([]const u8, []const u8);
const Scope = @import("../image_scope.zig").Scope;

pub const Recipe = recipe.Recipe;
pub const function = "linux_kernel";

/// The kernel when the file names no version. https://www.kernel.org/category/releases.html says how long its series gets
/// fixes. https://cdn.kernel.org/pub/linux/kernel/v7.x/sha256sums.asc has the digest of each version.
const default_version = "7.3.11";
const default_sha256 = "8113b22d40f3b971283e134e5c666b3ad7f3874d9c1e9bbc0356ca3ff6cfc65e";

/// The oldest series that castor compiles.
const oldest_version = [2]u32{ 6, 12 };

/// The arguments of `linux_kernel`.
pub const Declaration = struct {
    version: ?[]const u8 = null,
    sha256: ?[]const u8 = null,
    config: Options = .{ .entries = &.{} },
};

/// What a call of `linux_kernel` returns.
pub const LinuxKernel = struct {
    version: []const u8,
    /// Of the file linux-<version>.tar.xz on kernel.org.
    sha256: []const u8,
    /// From the name of each option to its value, as in the file `.config` of Linux.
    config: Options = .{ .entries = &.{} },

    /// A file can also make this value without a call of `linux_kernel`, so `iso_image` and `disk_image` check it again.
    pub fn check(kernel: LinuxKernel, scope: Scope) Error!void {
        _ = try read_version(scope, kernel.version);
        if (has_pem_text(kernel.sha256)) return scope.refuse("sha256", "it has the text of a PEM file. Give the SHA-256 of the source", .{});
        if (!is_sha256(kernel.sha256)) return scope.refuse("sha256", "\"{s}\" is not a SHA-256: 64 digits and letters from a to f", .{kernel.sha256});
        if (kernel.config.entries.len > limits.list_elements_max) return scope.refuse("config", "{d} options are more than {d}", .{ kernel.config.entries.len, limits.list_elements_max });
        for (kernel.config.entries) |option| try check_option(scope, option.key, option.value);
    }
};

fn check_option(scope: Scope, name: []const u8, value: []const u8) Error!void {
    if (has_pem_text(name) or has_pem_text(value)) return scope.refuse("config", "it has the text of a PEM file. An image must have no secret", .{});
    if (!is_option_name(name)) return refuse_option(scope, name, "\"{s}\" is not the name of an option, such as CONFIG_WIREGUARD", .{name});
    if (value.len > limits.kernel_cmdline_characters_max) return refuse_option(scope, name, "the value of {s} has {d} characters, and the limit is {d}", .{ name, value.len, limits.kernel_cmdline_characters_max });
    if (std.mem.eql(u8, name, "CONFIG_MODULES")) {
        if (std.mem.eql(u8, value, "n")) return;
        return refuse_option(scope, name, "castor builds no kernel modules, so CONFIG_MODULES must be \"n\". Leave it out, and set each driver to \"y\"", .{});
    }
    if (std.mem.eql(u8, value, "m")) return refuse_option(scope, name, "{s} = m needs kernel modules, and castor builds none. Use \"y\" to put the driver into the kernel", .{name});
    if (is_quoted(value) and !is_safe_text(value[1 .. value.len - 1])) return refuse_option(scope, name, "the value of {s} has a character that castor does not allow. Use only letters, digits, spaces and " ++ text_characters, .{name});
    if (!is_option_value(value)) return refuse_option(scope, name, "{s} = {s} is not a value that Linux takes. Use \"y\", \"n\", a number such as \"8\", or a text with its own quotes such as '\"text\"'", .{ name, value });
    for (recipe.fixed_options) |fixed| {
        if (std.mem.eql(u8, name, fixed) and !std.mem.eql(u8, value, "y")) return refuse_option(scope, name, "castor needs {s} to start the system, so it must be \"y\"", .{name});
    }
}

/// Marks the option in the file, and not the whole dict.
fn refuse_option(scope: Scope, name: []const u8, comptime format: []const u8, arguments: anytype) Error {
    scope.mistake.value = name;
    return scope.refuse("config", format, arguments);
}

/// Gives the files the function and its type. `mistake` must not move.
pub fn define(evaluator: *alondra.Evaluator, mistake: *Mistake) Error!void {
    try evaluator.define_type(LinuxKernel);
    try evaluator.define_function(function, mistake, declare);
}

fn declare(mistake: *Mistake, evaluator: *alondra.Evaluator, declaration: Declaration) Error!LinuxKernel {
    const scope: Scope = .{ .evaluator = evaluator, .function = function, .mistake = mistake };
    if (declaration.version == null and declaration.sha256 != null) return scope.refuse("sha256", "it needs the version that it belongs to. Give version too", .{});
    if (declaration.version != null and declaration.sha256 == null) {
        const version = try read_version(scope, declaration.version.?);
        return scope.refuse("version", "it needs the SHA-256 of its source. Give sha256 too, from https://cdn.kernel.org/pub/linux/kernel/v{d}.x/sha256sums.asc", .{version[0]});
    }
    const kernel: LinuxKernel = .{
        .version = declaration.version orelse default_version,
        .sha256 = declaration.sha256 orelse default_sha256,
        .config = declaration.config,
    };
    try kernel.check(scope);
    return kernel;
}

/// Returns the first two numbers of a version that castor can compile.
fn read_version(scope: Scope, text: []const u8) Error![2]u32 {
    if (has_pem_text(text)) return scope.refuse("version", "it has the text of a PEM file. Give a version such as " ++ default_version, .{});
    const version = parse_version(text) orelse return scope.refuse("version", "\"{s}\" is not a version of Linux, such as " ++ default_version, .{text});
    if (std.mem.order(u32, &version, &oldest_version) == .lt) return scope.refuse("version", "Linux {s} is older than {d}.{d}, the oldest that castor compiles", .{ text, oldest_version[0], oldest_version[1] });
    return version;
}

/// The first two numbers of a version such as `7.3` or `7.3.11`. Null for any other text, such as `7.4-rc1`.
fn parse_version(version: []const u8) ?[2]u32 {
    var parts = std.mem.splitScalar(u8, version, '.');
    const major = dique.text.parse_number(parts.first(), 9999) orelse return null;
    const minor = dique.text.parse_number(parts.next() orelse return null, 9999) orelse return null;
    if (parts.next()) |part| {
        const patch = dique.text.parse_number(part, 9999) orelse return null;
        // The name of the first version of a series is `7.3`, and not `7.3.0`.
        if (patch == 0 or parts.next() != null) return null;
    }
    return .{ major, minor };
}

fn is_sha256(text: []const u8) bool {
    return text.len == oci.Digest.hex_len and dique.text.has_only(text, std.ascii.isDigit, "abcdef");
}

fn is_option_name(name: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, name, "CONFIG_") orelse return false;
    return rest.len > 0 and name.len <= limits.image_name_bytes_max and dique.text.has_only(rest, std.ascii.isAlphanumeric, "_");
}

fn is_option_value(value: []const u8) bool {
    if (std.mem.eql(u8, value, "y") or std.mem.eql(u8, value, "n") or is_quoted(value)) return true;
    if (std.mem.cutPrefix(u8, value, "0x")) |digits| return digits.len > 0 and dique.text.has_only(digits, std.ascii.isHex, "");
    const digits = std.mem.cutPrefix(u8, value, "-") orelse value;
    return digits.len > 0 and dique.text.has_only(digits, std.ascii.isDigit, "");
}

fn is_quoted(value: []const u8) bool {
    return value.len >= 2 and value[0] == '"' and value[value.len - 1] == '"';
}

/// What a text can have besides letters, digits and spaces.
const text_characters = "_-+.,:/=@%";

/// Linux gives the texts of its options to `make` and to a shell, some of them without quotes. So a character such as `$`,
/// a backtick or `;` could run a command in the container.
fn is_safe_text(text: []const u8) bool {
    return dique.text.has_only(text, std.ascii.isAlphanumeric, " " ++ text_characters);
}

test {
    _ = recipe;
}
