//! The mistakes that the schema of cloud-init allows. cloud-init only logs them while the instance starts, or it writes a
//! wrong file.
const std = @import("std");
const alondra = @import("alondra");
const checker_module = @import("checker.zig");
const dique = @import("dique");
const types = @import("types.zig");

const Checker = checker_module.Checker;
const Error = alondra.Error;
const Path = checker_module.Path;

/// The octal digits of the permissions of a file: those of the owner, the group and others, and the special ones before.
const permission_digits_max = 4;

/// How often cloud-init runs a module.
const frequencies = [_][]const u8{ "always", "once", "once-per-instance" };

/// The options of a repository of yum with a password. The schema does not have them, and cloud-init accepts any case.
const secret_yum_options = [_][]const u8{ "password", "proxy_password" };

/// The settings of WireGuard with a key that must stay secret.
const secret_wireguard_settings = [_][]const u8{ "PrivateKey", "PresharedKey" };

pub fn check(checker: Checker, path: *const Path, record: anytype) Error!void {
    switch (@TypeOf(record)) {
        types.CloudConfig => {
            inline for (.{ "cloud_init_modules", "cloud_config_modules", "cloud_final_modules" }) |field| {
                try check_modules(checker, &path.at_name(field), @field(record, field) orelse &.{});
            }
            if (record.yum_repos) |repositories| try check_yum(checker, &path.at_name("yum_repos"), repositories);
        },
        types.Chef => try check_chef(checker, path, record),
        types.RandomSeed => try check_random_seed(checker, path, record),
        types.WireguardInterface => try check_wireguard(checker, path, record),
        types.WriteFile => try check_file(checker, path, record),
        else => {},
    }
}

/// A module can be a list: its name, its frequency and its arguments.
fn check_modules(checker: Checker, path: *const Path, modules: anytype) Error!void {
    for (modules, 0..) |module, index| {
        const inner = path.at_index(index);
        const parts = switch (module) {
            .choice => continue,
            .list => |parts| parts,
        };
        if (parts.len == 0) return checker.refuse(inner, "the list needs the name of a module", .{});
        if (std.meta.stringToEnum(types.Module, parts[0]) == null) return checker.refuse(inner.at_index(0), "\"{s}\" is not a module of cloud-init", .{parts[0]});
        if (parts.len > 1 and !is_one_of(parts[1], &frequencies)) return checker.refuse(inner.at_index(1), "\"{s}\" is not a frequency: always, once or once-per-instance", .{parts[1]});
    }
}

fn is_one_of(text: []const u8, known: []const []const u8) bool {
    for (known) |one| {
        if (std.mem.eql(u8, one, text)) return true;
    }
    return false;
}

fn check_yum(checker: Checker, path: *const Path, repositories: anytype) Error!void {
    for (repositories.entries) |repository| {
        const inner = path.at_name(repository.key);
        for (repository.value.entries) |option| {
            if (is_secret_yum_option(option.key)) return checker.refuse(inner.at_name(option.key), "it holds a secret, and other people can read user data. Write the file of the repository with a command in runcmd that gets the password from a secret store", .{});
        }
    }
}

fn is_secret_yum_option(name: []const u8) bool {
    for (secret_yum_options) |secret| {
        if (std.ascii.eqlIgnoreCase(name, secret)) return true;
    }
    return false;
}

fn check_chef(checker: Checker, path: *const Path, chef: types.Chef) Error!void {
    const certificate = chef.validation_cert orelse return;
    if (std.mem.eql(u8, certificate, "system")) return;
    return checker.refuse(path.at_name("validation_cert"), "it can be only \"system\", for a key that the image has. Any other text is a private key, and other people can read user data", .{});
}

fn check_random_seed(checker: Checker, path: *const Path, seed: types.RandomSeed) Error!void {
    const encoding = seed.encoding orelse return;
    switch (encoding) {
        .raw => {},
        .gz, .gzip => return checker.refuse(path.at_name("encoding"), "gzip gives binary data, which a text cannot hold. Use b64", .{}),
        .b64, .base64 => if (seed.data) |data| try check_base64(checker, path.at_name("data"), data),
    }
}

/// The settings of WireGuard have the form `PrivateKey = ...`, in any case.
fn check_wireguard(checker: Checker, path: *const Path, interface: types.WireguardInterface) Error!void {
    var lines = std.mem.tokenizeAny(u8, interface.content, "\r\n");
    while (lines.next()) |line| {
        const name = std.mem.trim(u8, std.mem.sliceTo(line, '='), &std.ascii.whitespace);
        for (secret_wireguard_settings) |secret| {
            if (std.ascii.eqlIgnoreCase(name, secret)) return checker.refuse(path.at_name("content"), "{s} is a secret, and other people can read user data. Set it with a PostUp command that reads the key from a file of the instance", .{secret});
        }
    }
}

fn check_file(checker: Checker, path: *const Path, file: types.WriteFile) Error!void {
    if (!std.mem.startsWith(u8, file.path, "/")) return checker.refuse(path.at_name("path"), "\"{s}\" does not start with /", .{file.path});
    if (file.permissions) |permissions| {
        if (!is_permissions(permissions)) return checker.refuse(path.at_name("permissions"), "\"{s}\" is not an octal number such as \"0644\"", .{permissions});
    }
    switch (file.encoding orelse return) {
        .@"text/plain" => {},
        .gz, .gzip => return checker.refuse(path.at_name("encoding"), "gzip gives binary data, which a text cannot hold. Use gz+b64", .{}),
        .@"gz+base64", .@"gzip+base64", .@"gz+b64", .@"gzip+b64", .b64, .base64 => if (file.content) |text| try check_base64(checker, path.at_name("content"), text),
    }
}

/// Python also reads the prefix `0o`.
fn is_permissions(text: []const u8) bool {
    const digits = std.mem.cutPrefix(u8, text, "0o") orelse text;
    if (digits.len == 0 or !dique.text.has_only(digits, is_octal_digit, "")) return false;
    return std.mem.trimStart(u8, digits, "0").len <= permission_digits_max;
}

fn is_octal_digit(byte: u8) bool {
    return byte >= '0' and byte <= '7';
}

fn check_base64(checker: Checker, path: Path, text: []const u8) Error!void {
    if (!is_base64(text)) return checker.refuse(path, "the text is not base64. Encode it, or leave out encoding for plain text", .{});
}

/// Python drops white space, and every other character too. The file would then have the wrong content.
fn is_base64(text: []const u8) bool {
    var count: usize = 0;
    var padding: usize = 0;
    for (text) |byte| {
        if (std.ascii.isWhitespace(byte)) continue;
        if (byte == '=') {
            padding += 1;
        } else if (padding > 0 or !(std.ascii.isAlphanumeric(byte) or byte == '+' or byte == '/')) {
            return false;
        }
        count += 1;
    }
    return count % 4 == 0 and padding <= 2;
}

test "permissions are octal" {
    for ([_][]const u8{ "0644", "644", "0", "7777", "07777", "0o755" }) |text| try std.testing.expect(is_permissions(text));
    for ([_][]const u8{ "", "0o", "0888", "u+x", "10000", " 0644", "-644" }) |text| try std.testing.expect(!is_permissions(text));
}

test "base64 has whole groups and its own characters" {
    for ([_][]const u8{ "", "YQ==", "YWI=", "YWJj", "YWJj\nYQ==\n", "+/+/" }) |text| try std.testing.expect(is_base64(text));
    for ([_][]const u8{ "YQ", "YQ=", "Y===", "YQ==YWJj", "YW-_", "a b!" }) |text| try std.testing.expect(!is_base64(text));
}
