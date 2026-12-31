//! Hides the strings in a source line that could have a secret, before castor prints the line with a mistake. castor
//! refuses an argument such as `secret_string`, but a file can still have it, and others can read the log of a run. The
//! message of the mistake stays as it is, so it can have the value of a variable.
const std = @import("std");
const alondra = @import("alondra");

const Allocator = std.mem.Allocator;

/// The parts of a name that say that a value is secret.
const secret_names = [_][]const u8{
    "password",         "secret_string", "secret_access_key", "credentials",    "api_key",
    // Those of cloud-init, and of the programs that it sets up.
    "chpasswd",         "hashed_passwd", "plain_text_passwd", "ssh_keys",       "private_key",
    "privatekey",       "presharedkey",  "private-cert",      "activation_key", "activation-key",
    "registration_key", "consumer_key",  "consumer_secret",   "token_secret",   "token_key",
    "validation_cert",
    // A URL of a proxy can have a password.
     "http_proxy",    "https_proxy",
};

/// The arguments with secrets whose names are also parts of other names. One with a record counts only in a statement that
/// has the record, because other functions have an argument with the same name.
const secret_arguments = [_]struct { record: ?[]const u8 = null, argument: []const u8 }{
    .{ .record = "SandboxOverrides", .argument = "env" },
    .{ .record = "SandboxPolicy", .argument = "base" },
    .{ .argument = "passwd" },
    .{ .argument = "token" },
};

/// A copy of the failure without the strings of the statements that have such a name. The lines of the failure are parts of
/// `sources`, and `arena` keeps the changed ones.
pub fn hide_in_failure(arena: Allocator, failure: *const alondra.Failure, sources: []const []const u8) Allocator.Error!alondra.Failure {
    var hidden = failure.*;
    hidden.position.source_line = try hide_in_line(arena, failure.position.source_line, sources);
    const type_errors = try arena.dupe(alondra.TypeError, failure.type_errors);
    for (type_errors) |*found| found.position.source_line = try hide_in_line(arena, found.position.source_line, sources);
    hidden.type_errors = type_errors;
    return hidden;
}

/// Puts an asterisk for each byte between quotes, so that the columns of the line stay the same.
fn hide_in_line(arena: Allocator, line: []const u8, sources: []const []const u8) Allocator.Error![]const u8 {
    if (!has_secret_name(find_statement(line, sources))) return line;
    const hidden = try arena.dupe(u8, line);
    var quote: ?u8 = null;
    var is_escaped = false;
    for (hidden) |*byte| {
        const opening = quote orelse {
            if (byte.* == '"' or byte.* == '\'') quote = byte.*;
            continue;
        };
        if (byte.* == opening and !is_escaped) {
            quote = null;
            continue;
        }
        is_escaped = byte.* == '\\' and !is_escaped;
        byte.* = '*';
    }
    return hidden;
}

/// The whole statement of a line, because the name of an argument can be on another line than its value. Returns only the
/// line when it is a part of no source.
fn find_statement(line: []const u8, sources: []const []const u8) []const u8 {
    for (sources) |source| {
        const offset = std.math.sub(usize, @intFromPtr(line.ptr), @intFromPtr(source.ptr)) catch continue;
        if (offset + line.len <= source.len) return statement_at(source, offset);
    }
    return line;
}

/// The statement around the line that starts at `offset`. It goes from a line that starts at the left edge to the next one,
/// so all of a function is one.
fn statement_at(source: []const u8, offset: usize) []const u8 {
    var start = offset;
    while (start > 0 and !starts_statement(source[start..])) {
        start = if (std.mem.findScalarLast(u8, source[0 .. start - 1], '\n')) |newline| newline + 1 else 0;
    }
    var end = offset;
    while (std.mem.findScalarPos(u8, source, end, '\n')) |newline| {
        end = newline + 1;
        if (starts_statement(source[end..])) return source[start..end];
    }
    return source[start..];
}

/// Whether the text starts with a line of a new statement, and not with an indented, empty or closing one, or a comment.
fn starts_statement(text: []const u8) bool {
    return text.len > 0 and std.mem.findScalar(u8, " \t\r\n)]}#", text[0]) == null;
}

fn has_secret_name(text: []const u8) bool {
    for (secret_names) |name| {
        if (std.ascii.findIgnoreCase(text, name) != null) return true;
    }
    return for (secret_arguments) |secret| {
        const has_record = if (secret.record) |record| std.mem.find(u8, text, record) != null else true;
        if (has_record and has_argument(text, secret.argument)) break true;
    } else false;
}

/// Whether the text has the whole name with a value, such as `env = ` or `"env": `.
fn has_argument(text: []const u8, name: []const u8) bool {
    var start: usize = 0;
    while (std.mem.findPos(u8, text, start, name)) |index| {
        start = index + name.len;
        const is_whole = index == 0 or !is_name_character(text[index - 1]);
        if (is_whole and starts_value(text[start..])) return true;
    }
    return false;
}

/// Whether the text after a name starts the value of an argument, or of the key of a dict.
fn starts_value(text: []const u8) bool {
    if (text.len > 0 and (text[0] == '"' or text[0] == '\'')) {
        return std.mem.startsWith(u8, std.mem.trimStart(u8, text[1..], " "), ":");
    }
    const rest = std.mem.trimStart(u8, text, " ");
    return std.mem.startsWith(u8, rest, "=") and !std.mem.startsWith(u8, rest, "==");
}

fn is_name_character(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

test "the strings of a line with a secret" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "secret_string = \"a1\",", "secret_string = \"**\"," },
        .{ "f(name = 'x', master_user_password = \"it's\")", "f(name = '*', master_user_password = \"****\")" },
        .{ "PASSWORD = 'a\\'b' + 'c'", "PASSWORD = '****' + '*'" },
        .{ "password = 'a\\\\' + 'b'", "password = '***' + '*'" },
        // The rest of a string of several lines is on lines that have no such name, and no mistake.
        .{ "password = \"\"\"ab", "password = \"\"\"**" },
        .{ "name = \"web\"", "name = \"web\"" },
        .{ "credentials = {'secret_access_key': 'a1'}", "credentials = {'*****************': '**'}" },
        .{ "f(api_key='a1')", "f(api_key='**')" },
        .{ "SandboxOverrides(env = {'A': 'a1'})", "SandboxOverrides(env = {'*': '**'})" },
        .{ "SandboxPolicy(base='a1')", "SandboxPolicy(base='**')" },
        .{ "SandboxPolicy(database = 'a1')", "SandboxPolicy(database = 'a1')" },
        .{ "SandboxPolicy(f(base == 'a1'))", "SandboxPolicy(f(base == 'a1'))" },
        .{ "def f(env = 'a1'):", "def f(env = 'a1'):" },
        .{ "cloud_init.User(passwd = 'a1')", "cloud_init.User(passwd = '**')" },
        .{ "cloud_init.User(name = 'a1', lock_passwd = True)", "cloud_init.User(name = 'a1', lock_passwd = True)" },
        .{ "cloud_init.UbuntuPro(token = 'a1')", "cloud_init.UbuntuPro(token = '**')" },
        .{ "U(passwd = 'a1')", "U(passwd = '**')" },
        .{ "users = [{'passwd': 'a1'}]", "users = [{'******': '**'}]" },
        .{ "User(**{\"passwd\" : 'a1'})", "User(**{\"******\" : '**'})" },
        .{ "ubuntu_advantage = {'token': 'a1'}", "ubuntu_advantage = {'*****': '**'}" },
        .{ "users = [{'lock_passwd': 'a1'}, 'passwd']", "users = [{'lock_passwd': 'a1'}, 'passwd']" },
        .{ "f(consumer_key = 'a1')", "f(consumer_key = '**')" },
        .{ "content = 'PrivateKey = a1'", "content = '***************'" },
    }) |case| {
        const line, const expected = case;
        const hidden = try hide_in_line(std.testing.allocator, line, &.{});
        // A line without such a name is not a copy.
        defer if (hidden.ptr != line.ptr) std.testing.allocator.free(hidden);
        try std.testing.expectEqualStrings(expected, hidden);
    }
}

test "a secret on another line than its name" {
    const source =
        \\web = f("web")
        \\f(
        \\    secret_string =
        \\        "a1" + 5,
        \\)
        \\g("x")
    ;
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "        \"a1\" + 5,", "        \"**\" + 5," },
        .{ "web = f(\"web\")", "web = f(\"web\")" },
        .{ "g(\"x\")", "g(\"x\")" },
    }) |case| {
        const text, const expected = case;
        const line = source[std.mem.find(u8, source, text).?..][0..text.len];
        const hidden = try hide_in_line(std.testing.allocator, line, &.{ "another file", source });
        defer if (hidden.ptr != line.ptr) std.testing.allocator.free(hidden);
        try std.testing.expectEqualStrings(expected, hidden);
    }
}
