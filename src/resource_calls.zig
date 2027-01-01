//! Finds the calls in a file that declare a resource. Their names can end like that of a secret, such as
//! `aws.secrets_manager_secret`, and they are no secret.
const std = @import("std");
const resource = @import("resources/resource.zig");
const source_tokens = @import("source_tokens.zig");

const Provider = resource.Provider;
const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// Where a name is. It says how far the value after the name goes.
pub const Place = enum {
    in_brackets,
    outside_brackets,
    /// In a statement with a bracket too many, too few or of the wrong kind. castor cannot tell where a value ends.
    unknown,
};

/// Whether the token is the name of a variable or an argument whose value is only a resource, as in
/// `key_secret = aws.secrets_manager_secret(name = "web")`. The resource is no secret, but more text after the call can be one.
pub fn is_resource_name(source: []const u8, token: Token, place: Place) bool {
    if (token.kind != .name or place == .unknown) return false;
    var tokens: Tokens = .{ .source = source, .position = token.end };
    const equals = tokens.next() orelse return false;
    const module = tokens.next() orelse return false;
    const dot = tokens.next() orelse return false;
    const function = tokens.next() orelse return false;
    const bracket = tokens.next() orelse return false;
    const is_call = equals.kind == .equals and bracket.kind == .open and source[bracket.start] == '(';
    if (!is_call or !std.mem.eql(u8, dot.text(source), ".")) return false;
    const provider = std.meta.stringToEnum(Provider, module.text(source)) orelse return false;
    return resource.find_in_module(provider, function.text(source)) != null and ends_with_call(tokens, place);
}

/// Whether a value ends with the call whose opening bracket is before `start`. In brackets, a value can go on in the next line,
/// and a comma ends it. Outside them, it ends with its line, and a comma makes it a tuple.
fn ends_with_call(start: Tokens, place: Place) bool {
    var tokens = start;
    var depth: usize = 1;
    while (depth > 0) switch ((tokens.next() orelse return false).kind) {
        .open => depth += 1,
        .close => depth -= 1,
        else => {},
    };
    while (tokens.next()) |token| switch (token.kind) {
        .comment => {},
        .newline => if (place == .outside_brackets) return true,
        .comma, .close => return place == .in_brackets,
        else => return false,
    };
    return true;
}

/// Whether the name is that of a function for a resource of castor, as in `aws.vpc` or `coreweave.cks_cluster`. Another name
/// in the module can be one with a secret in its arguments, such as `aws.secret`.
pub fn is_resource_function(source: []const u8, name: Token) bool {
    const module = std.mem.cutSuffix(u8, source[0..name.start], ".") orelse return false;
    return for (std.enums.values(Provider)) |provider| {
        const before = std.mem.cutSuffix(u8, module, @tagName(provider)) orelse continue;
        break !ends_with_name(before) and resource.find_in_module(provider, name.text(source)) != null;
    } else false;
}

/// Whether the text ends inside a name, as before the `aws` of `my_aws.` and of `a.aws.`, which are other modules.
fn ends_with_name(text: []const u8) bool {
    if (text.len == 0) return false;
    const last = text[text.len - 1];
    return last == '.' or last == '_' or !std.ascii.isAscii(last) or std.ascii.isAlphanumeric(last);
}

const Case = struct { []const u8, []const u8 };

fn expect_hidden(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    const hidden = try @import("hidden_strings.zig").hide_in_sources(gpa, &.{source});
    defer gpa.free(hidden);
    defer gpa.free(hidden[0]);
    try std.testing.expectEqualStrings(expected, hidden[0]);
}

test "a function of another module is no resource" {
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

test "a secret after the call of a resource" {
    for ([_]Case{
        .{ "app_secret = aws.vpc(\"a\") + \"b\"", "app_secret = aws.vpc(\"*\") + \"*\"" },
        .{ "app_secret = coreweave.cks_cluster(name = \"a\").id or \"b\"", "app_secret = coreweave.cks_cluster(name = \"*\").id or \"*\"" },
        .{ "app_secret = aws.vpc(\"a\") if x else \"b\"", "app_secret = aws.vpc(\"*\") if x else \"*\"" },
        .{ "app_secret = aws.vpc(\"a\"), \"b\"", "app_secret = aws.vpc(\"*\"), \"*\"" },
        .{ "app_secret = aws.vpc(\"a\") \"b\"", "app_secret = aws.vpc(\"*\") \"*\"" },
        .{ "app_secret = aws.vpc(\"a\") \\\n+ \"b\"", "app_secret = aws.vpc(\"*\") \\\n+ \"*\"" },
        .{ "app_secret = aws.vpc(\n\"a\",\n) + \"b\"", "app_secret = aws.vpc(\n\"*\",\n) + \"*\"" },
        .{ "user_data = aws.vpc(\"a\") + \"b\"", "user_data = aws.vpc(\"*\") + \"*\"" },
        // A comment can have the secret that was there before the resource.
        .{ "app_secret = aws.vpc(\"a\") # \"b\"", "app_secret = aws.vpc(\"a\") #****" },
        .{ "f(\n# b\napp_secret = aws.vpc(\"a\"),\n)", "f(\n#**\napp_secret = aws.vpc(\"a\"),\n)" },
        // In brackets, the value goes on in the next line.
        .{ "f(\napp_secret = aws.vpc(\"a\") # c\n\n+ \"b\",\nname = \"d\",\n)", "f(\napp_secret = aws.vpc(\"*\") #**\n\n+ \"*\",\nname = \"d\",\n)" },
        // A bracket is missing or wrong, so castor cannot tell where the call ends.
        .{ "app_secret = aws.vpc(\"a\"", "app_secret = aws.vpc(\"*\"" },
        .{ "f(app_secret = aws.vpc(\"a\" + \"b\")", "f(app_secret = aws.vpc(\"*\" + \"*\")" },
        .{ "f(app_secret = aws.vpc({\"a\": 5) + \"b\")", "f(app_secret = aws.vpc({\"*\": 5) + \"*\")" },
        .{ "app_secret = aws.vpc({\"a\": 5) + \"b\"}", "app_secret = aws.vpc({\"*\": 5) + \"*\"}" },
        .{ "app_secret = aws.vpc(\"a\"))", "app_secret = aws.vpc(\"*\"))" },
    }) |case| try expect_hidden(case[0], case[1]);
}

test "many calls in each other take little time" {
    for ([_][]const u8{
        "a_secret = aws.vpc(" ** 20_000,
        "a_secret = aws.vpc(" ** 64 ++ "x," ** 50_000 ++ ")" ** 64,
    }) |source| try expect_hidden(source, source);
}
