//! Hides the strings in a file that could have a secret, before castor prints lines of it with a mistake. castor refuses an
//! argument such as `secret_string`, but a file can still have it, and others can read the log of a run. The message of the
//! mistake stays as it is, so it can have the value of a variable.
const std = @import("std");
const has_lost_quote = @import("long_quotes.zig").has_lost_quote;
const masked_calls = @import("masked_calls.zig");
const resource_calls = @import("resource_calls.zig");
const secret_names = @import("secret_names.zig");
const source_tokens = @import("source_tokens.zig");
const wrong_quotes = @import("wrong_quotes.zig");

const Allocator = std.mem.Allocator;
const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;
const has_secret_end = secret_names.has_secret_end;
const has_secret_name = secret_names.has_secret_name;
const has_wrong_quote = wrong_quotes.has_wrong_quote;
const is_resource_function = resource_calls.is_resource_function;
const is_resource_name = resource_calls.is_resource_name;

/// An argument that can have a secret among other text. castor hides the strings of its lines.
const script_argument = "user_data";
/// The function that writes such a text from its arguments, and the module with the records for them.
const script_function = "cloud_config";
const script_module = "cloud_init";
/// A shorter number is no secret, as in `max_tokens = 4096`.
const secret_digits_min = 8;
/// The bytes of the quotes that a text editor can write. A name that castor looks for has none of them.
const curly_quote_bytes = "\xe2\x80\x98\x99\x9c\x9d";

/// Copies of the files, without the strings that could have a secret. Each place in a file stays the same.
pub fn hide_in_sources(arena: Allocator, sources: []const []const u8) Allocator.Error![]const []const u8 {
    const hidden = try arena.alloc([]const u8, sources.len);
    for (hidden, sources) |*copy, source| copy.* = try hide_in_source(arena, source);
    return hidden;
}

/// The offset of a line in the source that it is a part of, or null for another source.
pub fn offset_in(source: []const u8, line: []const u8) ?usize {
    const offset = std.math.sub(usize, @intFromPtr(line.ptr), @intFromPtr(source.ptr)) catch return null;
    return if (offset + line.len <= source.len) offset else null;
}

/// Puts an asterisk for each byte of the strings and of the comments that could have a secret.
fn hide_in_source(arena: Allocator, source: []const u8) Allocator.Error![]const u8 {
    const hidden = try arena.dupe(u8, source);
    var statements: Statements = .{ .source = source };
    while (statements.next()) |statement| {
        const is_secret = has_secret_name(source[statement.start..statement.end]);
        hide_in_statement(hidden, source, statement, is_secret);
    }
    const is_quote_lost = has_lost_quote(source);
    if (is_quote_lost) hide_from_private_line(source, hidden);
    masked_calls.hide_masked_calls(source, hidden, is_quote_lost);
    return hidden;
}

/// Hides each line from the first one with the name of a secret, because castor cannot tell where a string ends.
fn hide_from_private_line(source: []const u8, hidden: []u8) void {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var is_private = false;
    while (lines.next()) |line| {
        const start = offset_in(source, line).?;
        const end = start + line.len;
        if (is_private) {
            hide_text(hidden[start..end]);
        } else if (has_secret_name(line) or secret_names.has_secret_record(line) or is_private_name(source, .{ .kind = .comment, .start = start, .end = end })) {
            is_private = true;
            hide_line(line, hidden[start..end]);
        }
    }
}

fn hide_in_statement(hidden: []u8, source: []const u8, statement: Statement, is_secret: bool) void {
    const start: Tokens = .{ .source = source[0..statement.end], .position = statement.start };
    // A comment can have an old value of the argument beside it.
    const hides_comments = is_secret or has_private_line(start);
    if (!hides_comments) return;
    var lines: Lines = .{ .tokens = start };
    var value: OpenValue = .{};
    while (lines.next()) |line| {
        const hides_strings = value.has(line) or is_secret;
        if (hides_strings and line.is_broken) hide_line(source[line.start..line.end], hidden[line.start..line.end]) else line.hide(source, hidden, hides_strings);
    }
}

/// Follows a value that can be a secret from its first line to its last one.
const OpenValue = struct {
    /// The depth of the brackets before its first line. Null outside a value.
    depth: ?usize = null,

    /// Whether the next line of a statement has a part of such a value.
    fn has(value: *OpenValue, line: Line) bool {
        if (line.is_private) value.depth = @min(value.depth orelse line.least_depth, line.least_depth);
        const depth = value.depth orelse return false;
        if (line.ends_value(depth)) value.depth = null;
        return true;
    }
};

fn has_private_line(start: Tokens) bool {
    var lines: Lines = .{ .tokens = start };
    while (lines.next()) |line| {
        if (line.is_private or line.has_private_comment) return true;
    }
    return false;
}

/// The tokens up to a line end. A string with three quotes can make it longer than one line of the file.
const Line = struct {
    start: usize,
    end: usize,
    /// The least depth of the brackets in the line, and the one after it.
    least_depth: usize,
    end_depth: usize,
    /// Whether it has a name whose value can be a secret.
    is_private: bool = false,
    /// Whether it has such a name in a comment, such as an argument that somebody took out.
    has_private_comment: bool = false,
    /// Whether it has a quote too many or too few, such as `password = "a"b"`. There, a part of a string is outside the quotes.
    is_broken: bool = false,
    last: ?Token = null,
    /// Whether the token before the last one is the name of a secret.
    is_after_name: bool = false,
    /// Whether the value goes on after its last token.
    needs_next: bool = false,

    fn add(line: *Line, source: []const u8, previous: ?Token, token: Token) void {
        line.end = token.end;
        if (token.kind == .open) line.end_depth += 1;
        if (token.kind == .close) line.end_depth -|= 1;
        line.least_depth = @min(line.least_depth, line.end_depth);
        if (is_private_name(source, token)) {
            if (token.kind == .comment) line.has_private_comment = true else line.is_private = true;
        }
        if (has_wrong_quote(source, previous, token) or line.is_unquoted_secret(source, token)) line.is_broken = true;
        if (token.kind == .comment) return;
        line.needs_next = line.goes_on_after(source, token);
        line.is_after_name = if (line.last) |last| is_private_name(source, last) or has_secret_name(last.text(source)) else false;
        line.last = token;
    }

    /// Whether the token is a part of a secret without quotes, such as `api_token = 12345678` or `api_token = a-1/b`.
    fn is_unquoted_secret(line: Line, source: []const u8, token: Token) bool {
        const last = line.last orelse return false;
        if (token.kind != .other) return false;
        if (token.starts_number(source)) return line.is_after_name and token.end - token.start >= secret_digits_min and (last.kind == .equals or last.kind == .colon);
        // More than one sign can follow, as in `a+/b`.
        const next = std.mem.trimStart(u8, source[token.end..], "+-/");
        const is_inside_word = last.kind == .name and last.end == token.start and next.len > 0 and std.ascii.isAlphanumeric(next[0]);
        return is_inside_word and std.mem.findNone(u8, token.text(source), "+-/") == null;
    }

    /// Whether a value goes on after the token, which is the next one of the line.
    fn goes_on_after(line: Line, source: []const u8, token: Token) bool {
        return switch (token.kind) {
            .equals => true,
            .other => !token.starts_number(source),
            .string => token.is_unclosed,
            // The value can come after its name, as in `"--token",` on a line of its own.
            .comma => if (line.last) |last| last.kind == .string and is_private_name(source, last) and std.mem.findScalar(u8, last.text(source), ' ') == null else false,
            else => false,
        };
    }

    /// Whether a value that starts at this depth ends in the line. In brackets, only a comma or the closing bracket ends it.
    fn ends_value(line: Line, depth: usize) bool {
        if (line.end_depth < depth) return true;
        if (line.end_depth > depth or line.needs_next) return false;
        if (depth == 0) return true;
        return if (line.last) |last| last.kind == .comma else false;
    }

    fn hide(line: Line, source: []const u8, hidden: []u8, hides_strings: bool) void {
        var tokens: Tokens = .{ .source = source[0..line.end], .position = line.start };
        while (tokens.next()) |token| {
            if (token.kind == .comment or (token.kind == .string and hides_strings)) hide_token(source[token.start..token.end], hidden[token.start..token.end]);
        }
    }
};

const Lines = struct {
    tokens: Tokens,
    depth: usize = 0,

    fn next(lines: *Lines) ?Line {
        const start = lines.tokens.position;
        if (start == lines.tokens.source.len) return null;
        var line: Line = .{ .start = start, .end = start, .least_depth = lines.depth, .end_depth = lines.depth };
        var previous: ?Token = null;
        while (lines.tokens.next()) |token| : (previous = token) {
            if (token.kind == .newline) break;
            line.add(lines.tokens.source, previous, token);
        }
        lines.depth = line.end_depth;
        return line;
    }
};

/// Whether a name, or a word in a string or in a comment, says that a value beside it can be a secret. The name of a resource's
/// function, such as `aws.secrets_manager_secret`, does not.
fn is_private_name(source: []const u8, token: Token) bool {
    if (token.kind != .name and token.kind != .string and token.kind != .comment) return false;
    const text = token.text(source);
    if (token.kind == .name and is_resource_function(source, token) and std.mem.startsWith(u8, source[token.end..], "(")) return false;
    if (token.is_name(source, script_function) or token.is_name(source, script_module)) return true;
    if (std.ascii.findIgnoreCase(text, script_argument) != null) return !is_resource_name(source, token);
    var words = std.mem.tokenizeAny(u8, text, " \t\r\n=#\"'\\;(){}[]," ++ curly_quote_bytes);
    while (words.next()) |word| {
        const name = std.mem.trimEnd(u8, word, ":.");
        if (has_secret_end(name)) return !is_resource_name(source, token);
        // An ARN such as `arn:aws:secretsmanager:us-east-1:222222222222:secret:a` is no name and value.
        if (std.mem.startsWith(u8, name, "arn:")) continue;
        const colon = std.mem.findScalar(u8, name, ':') orelse continue;
        if (has_secret_end(name[0..colon])) return true;
    }
    return false;
}

/// Hides all of a broken line, because castor cannot tell which part is the secret. In `name = value`, the name stays.
/// With another sign beside the `=`, the name can be the end of a secret.
fn hide_line(line: []const u8, hidden: []u8) void {
    var tokens: Tokens = .{ .source = line };
    const name = tokens.next() orelse return;
    const equals = tokens.next() orelse name;
    const has_name = name.kind == .name and equals.kind == .equals and !wrong_quotes.is_beside_sign(line, equals);
    const start = if (has_name) equals.end else 0;
    hide_text(hidden[start..]);
}

pub fn hide_text(hidden: []u8) void {
    for (hidden) |*byte| {
        if (std.mem.findScalar(u8, " \t\r\n", byte.*) == null) byte.* = '*';
    }
}

/// Keeps the quotes, the number sign and the line ends.
pub fn hide_token(text: []const u8, hidden: []u8) void {
    const quote = std.mem.findAny(u8, text, "\"'#").?;
    const mark = text[quote];
    const start = std.mem.findNonePos(u8, text, quote, &.{mark}) orelse return;
    const end = if (mark == '#') text.len else std.mem.trimEnd(u8, text, &.{mark}).len;
    for (hidden[start..end]) |*byte| {
        if (byte.* != '\n' and byte.* != '\r') byte.* = '*';
    }
}

const Statement = struct { start: usize, end: usize };

/// The statements of a file. One goes from a line that starts at the left edge to the next such line, so all of a function is
/// one. A line inside brackets or inside a string starts none.
const Statements = struct {
    source: []const u8,
    start: usize = 0,

    fn next(statements: *Statements) ?Statement {
        const source = statements.source;
        const start = statements.start;
        if (start == source.len) return null;
        var tokens: Tokens = .{ .source = source, .position = start };
        var depth: usize = 0;
        while (tokens.next()) |token| {
            switch (token.kind) {
                .open => depth += 1,
                .close => depth -|= 1,
                .newline => if (depth == 0 and starts_statement(source[token.end..])) {
                    statements.start = token.end;
                    return .{ .start = start, .end = token.end };
                },
                else => {},
            }
        }
        statements.start = source.len;
        return .{ .start = start, .end = source.len };
    }
};

/// Whether the text starts with a line of a new statement, and not with an indented, empty or closing one, or a comment.
fn starts_statement(text: []const u8) bool {
    return text.len > 0 and std.mem.findScalar(u8, " \t\r\n)]}#", text[0]) == null;
}

fn expect_hidden(source: []const u8, expected: []const u8) !void {
    const hidden = try hide_in_source(std.testing.allocator, source);
    defer std.testing.allocator.free(hidden);
    try std.testing.expectEqualStrings(expected, hidden);
}

test "the strings of a statement with a secret" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "secret_string = \"a1\",", "secret_string = \"**\"," },
        .{ "f(name = 'x', master_user_password = \"it's\")", "f(name = '*', master_user_password = \"****\")" },
        .{ "PASSWORD = 'a\\'b' + 'c'", "PASSWORD = '****' + '*'" },
        .{ "password = 'a\\\\' + 'b'", "password = '***' + '*'" },
        .{ "password = \"\"\"ab", "password = *****" },
        .{ "password = 'a", "password = **" },
        .{ "password = '' # it is a1", "password = '' #*********" },
        .{ "name = \"web\"", "name = \"web\"" },
        .{ "credentials = {'secret_access_key': 'a1'}", "credentials = {'*****************': '**'}" },
        .{ "f(api_key='a1')", "f(api_key='**')" },
        .{ "VpnTunnelOptionsSpecification(pre_shared_key = 'a1')", "VpnTunnelOptionsSpecification(pre_shared_key = '**')" },
        .{ "SandboxOverrides(env = {'A': 'a1'})", "SandboxOverrides(env = {'*': '**'})" },
        .{ "SandboxPolicy(base='a1')", "SandboxPolicy(base='**')" },
        .{ "SandboxPolicy(database = 'a1')", "SandboxPolicy(database = 'a1')" },
        .{ "SandboxPolicy(f(base == 'a1'))", "SandboxPolicy(f(base == 'a1'))" },
        .{ "def f(env = 'a1'):", "def f(env = 'a1'):" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "a secret on another line than its name" {
    try expect_hidden(
        \\web = f("web")
        \\f(
        \\    secret_string =
        \\        "a1" + 5,
        \\)
        \\g("x")
        \\password = \
        \\"a1"
        \\h("x")
    ,
        \\web = f("web")
        \\f(
        \\    secret_string =
        \\        "**" + 5,
        \\)
        \\g("x")
        \\password = \
        \\"**"
        \\h("x")
    );
}

test "a secret in a string of several lines" {
    try expect_hidden(
        \\f(password = """
        \\a1
        \\  "b"
        \\""")
        \\g("x")
    ,
        \\f(password = """
        \\**
        \\*****
        \\""")
        \\g("x")
    );
}

test "a script can have a secret" {
    try expect_hidden(
        \\f(
        \\    # user_data = "a",
        \\    name = "x", # y
        \\    user_data = "a" + g(
        \\        "b",
        \\    ),
        \\    size = "c",
        \\)
        \\f(**{"user_data": "a"})
        \\web_user_data_base64 = "a"
        \\f(name = "x") # y
    ,
        \\f(
        \\    #*****************
        \\    name = "x", #**
        \\    user_data = "*" + g(
        \\        "*",
        \\    ),
        \\    size = "c",
        \\)
        \\f(**{"*********": "*"})
        \\web_user_data_base64 = "*"
        \\f(name = "x") # y
    );
}

test "a name that says that its value is a secret" {
    const names = [_][]const u8{
        "api_token = \"a\"",               "api_token += \"a\"",                                    "x[\"api_token\"][\"v\"] = \"a\"",     "user, api_token = \"b\", \"a\"",
        "(api_token, b) = (\"a\", 5)",     "f([(\"api_token\", \"a\")])",                           "x = 1 if api_token == \"a\" else 2",  "for api_token in [\"a\"]: pass",
        "api_token \"a\"",                 "f(env = {\"STRIPE_KEY\": \"a\"})",                      "tokens.append(\"a\")",                "api_token = aws_prefix + \"a\"",
        "x = 'API_TOKEN=a'",               "x = '{\"api_token\": \"a\"}'",                          "db_credentials[0] = \"a\"",           "f(1) # the old token: a",
        "f({\"api_token\":\n  \"a\"})",    "x_apikey = [\n\"a\",\n]",                               "api_token = \\\n\"a\"",               "f(\napi_token = b\n+ \"a\",\n)",
        "f(\napi_token = b or\n\"a\",\n)", "f(\napi_token =\n# c\n\n\"a\"\n)",                      "f({\n}, api_token = b.c(\n\"a\"\n))", "{\n\"name\": \"API_TOKEN\",\n\"value\": \"a\",\n}",
        "[\n\"--token\",\n\"a\",\n]",      "x = \"{\\\"api_token\\\": a}\"",                        "x = 'API_TOKEN: a'",                  "api_token = \u{201c}\"a\"\u{201d}",
        "set_api_token(\"a\", 5)",         "f(\nx(\napi_token = b\n), db_token = g(b,\n\"a\"),\n)",
    };
    for (names) |source| {
        const hidden = try hide_in_source(std.testing.allocator, source);
        defer std.testing.allocator.free(hidden);
        for ([_][]const u8{ "\"a\"", "=a'", ": a" }) |secret| try std.testing.expectEqual(null, std.mem.find(u8, hidden, secret));
    }
}

test "a function of another module is no resource" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "my_aws.secrets_manager_secret(\"a\")", "my_aws.secrets_manager_secret(\"*\")" },
        .{ "a.aws.secrets_manager_secret(\"a\")", "a.aws.secrets_manager_secret(\"*\")" },
        .{ "secrets_manager_secret(\"a\")", "secrets_manager_secret(\"*\")" },
        // castor has no such function.
        .{ "x = aws.secret(name = \"a\")", "x = aws.secret(name = \"*\")" },
        .{ "app_secret = aws.secret(name = \"a\")", "app_secret = aws.secret(name = \"*\")" },
        .{ "host_secret = redfish.service(name = \"a\")", "host_secret = redfish.service(name = \"a\")" },
        .{ "host_secret = aws.service(name = \"a\")", "host_secret = aws.service(name = \"*\")" },
        .{ "x = aws.cloud_config(runcmd = [\"a\"])", "x = aws.cloud_config(runcmd = [\"*\"])" },
        .{ "x = coreweave.secret(\"a\")", "x = coreweave.secret(\"*\")" },
        .{ "web_key = my_coreweave.object_storage_access_key(name = \"a\")", "web_key = my_coreweave.object_storage_access_key(name = \"*\")" },
        .{ "web_key = coreweave_object_storage_access_key(name = \"a\")", "web_key = coreweave_object_storage_access_key(name = \"*\")" },
        // The function is in the other module.
        .{ "app_secret = aws.cks_cluster(\"a\")", "app_secret = aws.cks_cluster(\"*\")" },
        .{ "app_secret = coreweave.vpc(\"a\")", "app_secret = coreweave.vpc(\"*\")" },
        .{ "api_token = aws .5 vpc(\"a\")", "api_token = aws .5 vpc(\"*\")" },
        .{ "api_token = aws + vpc(\"a\")", "api_token = aws + vpc(\"*\")" },
        .{ "app_secret = aws.b + f(\"a\")", "app_secret = aws.b + f(\"*\")" },
        .{ "app_secret = aws", "app_secret = aws" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "a line without a secret stays as it is" {
    for ([_][]const u8{
        "aws.secrets_manager_secret(name = \"a\")",
        "payment_secret = aws.secrets_manager_secret(name = \"a\")",
        "f(x = [aws.secrets_manager_secret(name = \"a\")])",
        "f({\"token.actions.githubusercontent.com:sub\": \"a\"}, kms_key_id = \"b\")",
        "f(\nkms_key = \"a\",\n)",
        "f(resources = [\"arn:aws:secretsmanager:us-east-1:222222222222:secret:a\"])",
        "name = \"ab\"cd\"",
        "coreweave.object_storage_access_key(\nname = \"a\",\nduration_seconds = \"b\",\n)",
        "web_key = coreweave.object_storage_access_key(name = \"a\")",
        "user_data = a + 0x1F + 1e5 + 1e+5",
        "f(max_tokens = 4096, a = b)",
    }) |source| try expect_hidden(source, source);
    // In brackets, the value ends with its comma.
    try expect_hidden("f(\n    api_token = \"a\", # b\n    name = \"b\",\n)", "f(\n    api_token = \"*\", #**\n    name = \"b\",\n)");
    // Outside them, it ends with its line, also in a function.
    try expect_hidden("def f():\n    files_key = \"a\"\n    g(\"b\")", "def f():\n    files_key = \"*\"\n    g(\"b\")");
}

test "a quote too many or too few in a secret" {
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "password = 'it's cd'", "password = ***** ***" },
        .{ "f(password = \"ab\"cd\")", "********** * ********" },
        .{ "api_token = ab==\"", "api_token = *****" },
        .{ "password = a1!==b", "password = ******" },
        .{ "f(\n    password = \"a\nb1=/= \",\n)", "f(\n    password = **\n***** **\n)" },
        .{ "password = a1/!=b", "password = ******" },
        .{ "x = 5e-db_token(\"a1\")", "x = *****************" },
        .{ "files_key = a1 + \"b\\\"", "files_key = ** * ****" },
        .{ "api_token = ab!\"", "api_token = ****" },
        .{ "api_token = \"ab\"$cd$\"ef\"", "api_token = ************" },
        .{ "api_token = \"ab\",cd\"", "api_token = ********" },
        .{ "api_token = \u{201c}ab\u{201d}", "api_token = ********" },
        .{ "f(api_token = 9ab,)", "*********** * *****" },
        .{ "user_data = \"\"\"#!b\nc\n\nd = \"\"\"#!b\nexport T=e\n", "user_data = ******\n*\n\n**********\n****** ***\n" },
        .{ "x = SandboxOverrides(env\t= {\"a\": \"b\"})", "x = SandboxOverrides(env\t= {\"*\": \"*\"})" },
        .{ "api_token = xoxb-123-ab,", "api_token = ************" },
        .{ "password = ab2-cd/9", "password = ********" },
        .{ "password = ab+/cd--e", "password = *********" },
        .{ "password = 0x1_ab", "password = ******" },
        .{ "x = 1.api_token = ab-c", "x = *********** * ****" },
        .{ "api_token = 84729163", "api_token = ********" },
        .{ "api_token = ab#cd\"", "api_token = ******" },
        .{ "f({\u{201c}api_token\u{201d}: \u{201c}ab\u{201d}})", "******************* **********" },
        .{ "a = \"\"\"b\"\nuser_data = \"\"\"#!c\nexport T=d\n\"\"\"\n", "a = \"\"\"**\n******************\n****** ***\n***\n" },
        .{ "a = \"\"\"b\"\nf(\napi_token = \"\"\"\nYQ=\n\"\"\")", "a = \"\"\"**\n**\n***************\n***\n****" },
        .{ "a = \"\"\"b\"\nSandboxOverrides(\nenv = c)", "a = *****\n*****************\n*** * **" },
        .{ "f(\"api_token\", ab:cd\"ef\")", "************** **********" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "a long broken line takes little time" {
    const source = "password = " ++ "\"a\"" ** 20_000;
    const hidden = try hide_in_source(std.testing.allocator, source);
    defer std.testing.allocator.free(hidden);
    try std.testing.expectEqual(null, std.mem.findScalar(u8, hidden["password".len..], 'a'));
}
