//! Finds the arguments of castor's functions that take a `Secret`, and hides the plain texts in them before castor prints
//! lines of the file. The declaration of the function gives the type. So this also works for a file whose types castor did not
//! check, such as one with a mistake in its syntax.
const std = @import("std");
const alondra = @import("alondra");
const encrypted_secret = @import("builtin/encrypted_secret.zig");
const hidden_strings = @import("hidden_strings.zig");
const Resource = @import("resources/resource.zig").Resource;
const source_tokens = @import("source_tokens.zig");

const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// An argument with the type `Secret`. No record in an argument has such a field today. The function has its full name, such as `redfish.service`.
const Argument = struct { function: []const u8, name: []const u8 };

const arguments = find_arguments();

/// castor takes deeper brackets for one. alondra refuses a file with so many.
const bracket_depth_max = 256;

fn find_arguments() []const Argument {
    @setEvalBranchQuota(100_000);
    comptime var found: []const Argument = &.{};
    inline for (@typeInfo(Resource).@"union".fields) |function| {
        inline for (@typeInfo(function.type).@"struct".fields) |field| {
            const Type = if (@typeInfo(field.type) == .optional) @typeInfo(field.type).optional.child else field.type;
            if (Type == alondra.Handle(encrypted_secret.Secret)) found = found ++ .{Argument{ .function = function.name, .name = field.name }};
        }
    }
    return found;
}

fn takes_secret(function: []const u8, name: []const u8) bool {
    return for (arguments) |argument| {
        if (std.mem.eql(u8, argument.function, function) and std.mem.eql(u8, argument.name, name)) break true;
    } else false;
}

/// Hides the texts in each call that the file writes with the name of the function, as in `redfish.service(...)`.
pub fn hide_in_calls(source: []const u8, hidden: []u8) void {
    var scanner: Scanner = .{ .tokens = .{ .source = source } };
    scanner.hide(hidden);
}

/// Hides the texts in one call of the function, which the file can call by another name. `call` starts at its parenthesis. Each
/// text stays when the function takes no secret.
pub fn hide_in_call(source: []const u8, call: alondra.Range, function: []const u8, hidden: []u8) void {
    for (arguments) |argument| {
        if (std.mem.eql(u8, argument.function, function)) break;
    } else return;
    var scanner: Scanner = .{ .tokens = .{ .source = source[0..call.end], .position = call.start }, .first_function = function };
    scanner.hide(hidden);
}

/// Hides the texts in a value that is in the place of a `Secret`.
pub fn hide_value(source: []const u8, value: alondra.Range, hidden: []u8) void {
    var scanner: Scanner = .{ .tokens = .{ .source = source[0..value.end], .position = value.start } };
    scanner.levels[0] = .{ .is_in_secret = true, .is_hidden = true };
    scanner.hide(hidden);
}

/// What castor knows about the inside of one open bracket.
const Level = struct {
    /// Null for a bracket that is no call of a function in `arguments`, or of `encrypted_secret`.
    function: ?[]const u8 = null,
    /// Whether the bracket is a part of a value for a secret.
    is_in_secret: bool = false,
    /// Whether castor hides the texts of the argument that it reads now.
    is_hidden: bool = false,

    fn start_argument(level: *Level, name: []const u8) void {
        const function = level.function orelse return;
        if (takes_secret(function, name)) level.is_hidden = true;
        // The path and the names are no secret. They help to find the mistake.
        const is_reference = std.mem.eql(u8, function, encrypted_secret.function);
        if (is_reference and (std.mem.eql(u8, name, "file") or std.mem.eql(u8, name, "names"))) level.is_hidden = false;
    }
};

/// Reads the tokens once. The names stay, because they help to find the mistake.
const Scanner = struct {
    tokens: Tokens,
    /// The function of the first bracket.
    first_function: ?[]const u8 = null,
    /// The first level is outside all brackets.
    levels: [bracket_depth_max + 1]Level = @splat(.{}),
    depth: usize = 0,
    /// The last tokens before the next one, without line ends and comments.
    before: [3]?Token = @splat(null),

    fn hide(scanner: *Scanner, hidden: []u8) void {
        const source = scanner.tokens.source;
        while (scanner.tokens.next()) |token| {
            if (scanner.level().is_hidden) hidden_strings.hide_literal(token, source, hidden);
            switch (token.kind) {
                .newline, .comment => continue,
                .open => scanner.open(token),
                .close => scanner.depth -|= 1,
                .comma => scanner.level().is_hidden = scanner.level().is_in_secret,
                .equals => if (scanner.before[2]) |name| scanner.level().start_argument(name.text(source)),
                // The dict after `**` can have the argument.
                .other => if (std.mem.eql(u8, token.text(source), "**") and scanner.level().function != null) {
                    scanner.level().is_hidden = true;
                },
                else => {},
            }
            scanner.before = .{ scanner.before[1], scanner.before[2], token };
        }
    }

    fn level(scanner: *Scanner) *Level {
        return &scanner.levels[@min(scanner.depth, bracket_depth_max)];
    }

    fn open(scanner: *Scanner, bracket: Token) void {
        const is_in_secret = scanner.level().is_hidden;
        scanner.depth += 1;
        scanner.level().* = .{ .function = scanner.first_function orelse scanner.function_before(bracket), .is_in_secret = is_in_secret, .is_hidden = is_in_secret };
        scanner.first_function = null;
    }

    /// The function whose name is before the bracket.
    fn function_before(scanner: *const Scanner, bracket: Token) ?[]const u8 {
        const source = scanner.tokens.source;
        if (source[bracket.start] != '(') return null;
        const name = scanner.before[2] orelse return null;
        if (name.is_name(source, encrypted_secret.function)) return encrypted_secret.function;
        const module = scanner.before[0] orelse return null;
        if (!std.mem.eql(u8, scanner.before[1].?.text(source), ".")) return null;
        return for (arguments) |argument| {
            const wanted_module, const wanted_name = std.mem.cut(u8, argument.function, ".").?;
            if (module.is_name(source, wanted_module) and name.is_name(source, wanted_name)) break argument.function;
        } else null;
    }
};

fn expect_hidden(source: []const u8, expected: []const u8) !void {
    const hidden = try std.testing.allocator.dupe(u8, source);
    defer std.testing.allocator.free(hidden);
    hide_in_calls(source, hidden);
    try std.testing.expectEqualStrings(expected, hidden);
}

test "the arguments for a secret" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "redfish.service(name = 'a', password = 'b')", "redfish.service(name = 'a', password = '*')" },
        .{ "redfish . service (\n  password = # c\n  'b' + 5, username = 'd')", "redfish . service (\n  password = #**\n  '*' + *, username = 'd')" },
        .{ "redfish.service(**{'password': 'b'})", "redfish.service(**{'********': '*'})" },
        .{ "redfish.service(url = aws.vpc(password = 'a'), password = 'b')", "redfish.service(url = aws.vpc(password = 'a'), password = '*')" },
        // A line end and a comment can be before the equals sign.
        .{ "redfish.service(password # c\n  = 'b' + 5)", "redfish.service(password # c\n  = '*' + *)" },
        .{ "redfish.service(password = ('b', 'c'), name = 'd')", "redfish.service(password = ('*', '*'), name = 'd')" },
        // A mistake in the syntax.
        .{ "] redfish.service(password = 'b' 'c", "] redfish.service(password = '*' '*" },
        .{ "redfish.service(password)", "redfish.service(password)" },
        // The path and the names are no secret, but a text in place of them can be one.
        .{ "redfish.service(password = encrypted_secret(file = 'a', names = ['b']))", "redfish.service(password = encrypted_secret(file = 'a', names = ['b']))" },
        .{ "redfish.service(password = encrypted_secret(file = 'a') or 'b')", "redfish.service(password = encrypted_secret(file = 'a') or '*')" },
        .{ "redfish.service(password = encrypted_secret('b'))", "redfish.service(password = encrypted_secret('*'))" },
        .{ "redfish.service(password = encrypted_secret(value = 'b', file = 'a'))", "redfish.service(password = encrypted_secret(value = '*', file = 'a'))" },
        .{ "redfish.service(password = encrypted_secret(str('b')))", "redfish.service(password = encrypted_secret(str('*')))" },
        // Another function has no secret.
        .{ "password = 'a'\nf(password = 'a')\nredfish['service'](password = 'a')", "password = 'a'\nf(password = 'a')\nredfish['service'](password = 'a')" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "a call with another name" {
    const source = "make(secret_string = 'a')";
    var hidden = source.*;
    hide_in_call(source, .{ .start = "make".len, .end = source.len }, "aws.secrets_manager_secret", &hidden);
    try std.testing.expectEqualStrings("make(secret_string = '*')", &hidden);
}

test "a call of a function that takes no secret" {
    const source = "make(**{'name': 'a'})";
    var hidden = source.*;
    hide_in_call(source, .{ .start = "make".len, .end = source.len }, "aws.vpc", &hidden);
    try std.testing.expectEqualStrings(source, &hidden);
}

test "the texts of a value" {
    const source = "a = [b, 12.5, 'c' + \"\"\"d\ne\"\"\", # f\n g(-3)], 'h'";
    var hidden = source.*;
    hide_value(source, .{ .start = "a = ".len, .end = source.len - ", 'h'".len }, &hidden);
    try std.testing.expectEqualStrings("a = [b, ****, '*' + \"\"\"*\n*\"\"\", #**\n g(-*)], 'h'", &hidden);
}

test "a long file takes little time" {
    inline for (.{ "redfish.service(", "redfish.service(password = ", "(", "password = ", "** ", "encrypted_secret(file = " }) |text| {
        const source = "redfish.service(" ++ text ** 100_000;
        const hidden = try std.testing.allocator.dupe(u8, source);
        defer std.testing.allocator.free(hidden);
        hide_in_calls(source, hidden);
    }
}
