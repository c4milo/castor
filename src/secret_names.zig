//! The names in a file that say that a value is a secret.
const std = @import("std");

/// The parts of a name that say that a value is secret. castor hides the strings of the whole statement. Case, underscores and
/// hyphens do not count, so `presharedkey` is also `pre_shared_key` and `PreSharedKey`, the name in CloudFormation.
const statement_names = [_][]const u8{
    "password",         "secret_string",    "secret_access_key", "credentials",    "api_key",
    // Those of cloud-init, and of the programs that it sets up, and the first line of a private key in PEM form.
    "chpasswd",         "hashed_passwd",    "plain_text_passwd", "ssh_keys",       "private_key",
    "privatekey",       "presharedkey",     "private-cert",      "activation_key", "activation-key",
    "registration_key", "consumer_key",     "consumer_secret",   "token_secret",   "token_key",
    "validation_cert",  "private key-----",
    // A URL of a proxy can have a password.
    "http_proxy",        "https_proxy",
};
/// An argument that says where AWS keeps a key. It has no secret, although it starts with one of `statement_names`.
const harmless_name = "pre_shared_key_storage";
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

/// Whether a text has the first or the last line of a PEM file. A person can write the text of a private key where its path
/// belongs, and then a message must not show it.
pub fn has_pem_text(text: []const u8) bool {
    return std.mem.find(u8, text, "-----BEGIN ") != null or std.mem.find(u8, text, "-----END ") != null;
}

/// Whether a statement has the name of a secret, so that castor hides all of its strings.
pub fn has_secret_name(text: []const u8) bool {
    for (0..text.len) |start| {
        if (starts_with_statement_name(text[start..])) return true;
    }
    return for (secret_arguments) |secret| {
        const has_record = if (secret.record) |record| std.mem.find(u8, text, record) != null else true;
        if (has_record and has_argument(text, secret.argument)) break true;
    } else false;
}

fn starts_with_statement_name(text: []const u8) bool {
    if (starts_with_name(text, harmless_name)) return false;
    return for (statement_names) |name| {
        if (starts_with_name(text, name)) break true;
    } else false;
}

/// Whether the text starts with the name, without a look at case, underscores and hyphens.
fn starts_with_name(text: []const u8, name: []const u8) bool {
    if (text.len == 0 or is_separator(text[0])) return false;
    var position: usize = 0;
    for (name) |byte| {
        if (is_separator(byte)) continue;
        while (position < text.len and is_separator(text[position])) position += 1;
        if (position == text.len or std.ascii.toLower(text[position]) != byte) return false;
        position += 1;
    }
    return true;
}

fn is_separator(byte: u8) bool {
    return byte == '_' or byte == '-';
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

const Case = struct { []const u8, []const u8 };

fn expect_hidden(cases: []const Case) !void {
    const hide_in_sources = @import("hidden_strings.zig").hide_in_sources;
    const gpa = std.testing.allocator;
    for (cases) |case| {
        const hidden = try hide_in_sources(gpa, &.{case[0]});
        defer gpa.free(hidden);
        defer gpa.free(hidden[0]);
        try std.testing.expectEqualStrings(case[1], hidden[0]);
    }
}

test "the names of secrets in cloud-init" {
    try expect_hidden(&.{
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
    });
}

test "the pre-shared key of a VPN tunnel" {
    try expect_hidden(&.{
        .{ "VpnTunnelOptionsSpecification(pre_shared_key = 'a1')", "VpnTunnelOptionsSpecification(pre_shared_key = '**')" },
        .{ "f(PreSharedKey = 'a1')", "f(PreSharedKey = '**')" },
        .{ "f(preshared_key = 'a1')", "f(preshared_key = '**')" },
        .{ "f(PRE_SHARED_KEY = 'a1')", "f(PRE_SHARED_KEY = '**')" },
        .{ "f({'pre-shared-key': 'a1'})", "f({'**************': '**'})" },
        .{ "f({'pre_shared_key': 'a1'})", "f({'**************': '**'})" },
        .{ "my_pre_shared_key = 'a1'", "my_pre_shared_key = '**'" },
        .{ "f(\n    pre_shared_key =\n        'a1',\n)", "f(\n    pre_shared_key =\n        '**',\n)" },
        .{ "f(pre_shared_key_storage = 'Standard')", "f(pre_shared_key_storage = 'Standard')" },
        .{ "f(PreSharedKeyStorage = 'Standard')", "f(PreSharedKeyStorage = 'Standard')" },
        .{ "f(pre_shared_key_storage = 'Standard', pre_shared_key = 'a1')", "f(pre_shared_key_storage = '********', pre_shared_key = '**')" },
    });
}

test "a name of CloudFormation" {
    try expect_hidden(&.{
        .{ "f(SecretString = 'a1')", "f(SecretString = '**')" },
        .{ "f({'SecretAccessKey': 'a1'})", "f({'***************': '**'})" },
        .{ "f(__ = 'a1')", "f(__ = 'a1')" },
    });
}
