//! The names in a file that say that a value is a secret.
const std = @import("std");

/// The parts of a name that say that a value is secret. castor hides the strings of the whole statement.
const statement_names = [_][]const u8{
    "password",         "secret_string",  "secret_access_key", "credentials",    "api_key",
    // Those of cloud-init, and of the programs that it sets up.
    "chpasswd",         "hashed_passwd",  "plain_text_passwd", "ssh_keys",       "private_key",
    "privatekey",       "presharedkey",   "private-cert",      "activation_key", "activation-key",
    "registration_key", "consumer_key",   "consumer_secret",   "token_secret",   "token_key",
    "validation_cert",
    // The key of the tunnels of a VPN connection.
     "pre_shared_key",
    // A URL of a proxy can have a password.
    "http_proxy",        "https_proxy",
};
/// The arguments with secrets whose names are also parts of other names. One with a record counts only in a statement that
/// has the record, because other functions have an argument with the same name.
const secret_arguments = [_]struct { record: ?[]const u8 = null, argument: []const u8 }{
    .{ .record = "SandboxOverrides", .argument = "env" },
    .{ .record = "SandboxPolicy", .argument = "base" },
    .{ .argument = "passwd" },
    .{ .argument = "token" },
};
/// The ends of the names whose value is often a secret, such as `api_token` or `STRIPE_KEY`. castor hides the strings of their
/// lines.
const secret_ends = [_][]const u8{ "token", "tokens", "secret", "secrets", "credential", "credentials", "_key", "-key", "apikey", "passphrase" };
/// Names with such an end that are no secret.
const plain_ends = [_][]const u8{ "kms_key", "public_key" };

/// Whether a statement has the name of a secret, so that castor hides all of its strings.
pub fn has_secret_name(text: []const u8) bool {
    for (statement_names) |name| {
        if (std.ascii.findIgnoreCase(text, name) != null) return true;
    }
    return for (secret_arguments) |secret| {
        const has_record = if (secret.record) |record| std.mem.find(u8, text, record) != null else true;
        if (has_record and has_argument(text, secret.argument)) break true;
    } else false;
}

/// Whether the text has a record with an argument in `secret_arguments`, whose name can be on a later line.
pub fn has_secret_record(text: []const u8) bool {
    return for (secret_arguments) |secret| {
        const record = secret.record orelse continue;
        if (std.mem.find(u8, text, record) != null) break true;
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
    const spaces = " \t\r\n\\";
    if (text.len > 0 and (text[0] == '"' or text[0] == '\'')) {
        return std.mem.startsWith(u8, std.mem.trimStart(u8, text[1..], spaces), ":");
    }
    const rest = std.mem.trimStart(u8, text, spaces);
    return std.mem.startsWith(u8, rest, "=") and !std.mem.startsWith(u8, rest, "==");
}

fn is_name_character(byte: u8) bool {
    return std.ascii.isAlphanumeric(byte) or byte == '_';
}

/// Whether a name has an end that says that its value is a secret.
pub fn has_secret_end(name: []const u8) bool {
    for (plain_ends) |end| {
        if (std.ascii.endsWithIgnoreCase(name, end)) return false;
    }
    for (secret_ends) |end| {
        if (std.ascii.endsWithIgnoreCase(name, end)) return true;
    }
    return false;
}

test "the names of secrets in cloud-init" {
    const hide_in_sources = @import("hidden_strings.zig").hide_in_sources;
    const gpa = std.testing.allocator;
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "cloud_init.User(passwd = 'a1')", "cloud_init.User(passwd = '**')" },
        .{ "User(name = 'a1', lock_passwd = True)", "User(name = 'a1', lock_passwd = True)" },
        // castor hides all the strings of a record of cloud-init.
        .{ "cloud_init.User(name = 'a1', lock_passwd = True)", "cloud_init.User(name = '**', lock_passwd = True)" },
        .{ "cloud_init.UbuntuPro(token = 'a1')", "cloud_init.UbuntuPro(token = '**')" },
        .{ "U(passwd = 'a1')", "U(passwd = '**')" },
        .{ "users = [{'passwd': 'a1'}]", "users = [{'******': '**'}]" },
        .{ "User(**{\"passwd\" : 'a1'})", "User(**{\"******\" : '**'})" },
        .{ "ubuntu_advantage = {'token': 'a1'}", "ubuntu_advantage = {'*****': '**'}" },
        .{ "users = [{'lock_passwd': 'a1'}, 'passwd']", "users = [{'lock_passwd': 'a1'}, 'passwd']" },
        .{ "f(consumer_key = 'a1')", "f(consumer_key = '**')" },
        .{ "content = 'PrivateKey = a1'", "content = '***************'" },
        // The name and the value on different lines.
        .{ "User(\n    passwd =\n        'a1',\n    name = 'b',\n)", "User(\n    passwd =\n        '**',\n    name = '*',\n)" },
        .{ "User(**{\n    'passwd'\n    : 'a1'})", "User(**{\n    '******'\n    : '**'})" },
    }) |case| {
        const hidden = try hide_in_sources(gpa, &.{case[0]});
        defer gpa.free(hidden);
        defer gpa.free(hidden[0]);
        try std.testing.expectEqualStrings(case[1], hidden[0]);
    }
}
