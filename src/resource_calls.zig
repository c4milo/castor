//! Finds the calls in a file that declare a resource. Their names can end like that of a secret, such as
//! `aws.secrets_manager_secret`, and they are no secret.
const std = @import("std");
const resource = @import("resources/resource.zig");
const source_tokens = @import("source_tokens.zig");

const Provider = resource.Provider;
const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// Whether the token is the name of a variable for a resource, as in `key_secret = aws.secrets_manager_secret(`. The resource
/// is no secret.
pub fn is_resource_name(source: []const u8, token: Token) bool {
    if (token.kind != .name) return false;
    var tokens: Tokens = .{ .source = source, .position = token.end };
    const equals = tokens.next() orelse return false;
    if (equals.kind != .equals) return false;
    const module = tokens.next() orelse return false;
    const dot = tokens.next() orelse return false;
    if (is_coreweave_function(module.text(source))) return is_bracket(source, dot);
    const function = tokens.next() orelse return false;
    const bracket = tokens.next() orelse return false;
    if (!is_bracket(source, bracket) or !std.mem.eql(u8, dot.text(source), ".")) return false;
    const provider = std.meta.stringToEnum(Provider, module.text(source)) orelse return false;
    return resource.find_in_module(provider, function.text(source)) != null;
}

fn is_bracket(source: []const u8, token: Token) bool {
    return token.kind == .open and source[token.start] == '(';
}

/// Whether the name is that of a function for a resource of castor, as in `aws.vpc` or `coreweave_networking_vpc`. Another
/// name in the module can be one with a secret in its arguments, such as `aws.secret`.
pub fn is_resource_function(source: []const u8, name: Token) bool {
    const module = std.mem.cutSuffix(u8, source[0..name.start], ".") orelse return is_coreweave_function(name.text(source));
    return for (std.enums.values(Provider)) |provider| {
        const before = std.mem.cutSuffix(u8, module, @tagName(provider)) orelse continue;
        break !ends_with_name(before) and resource.find_in_module(provider, name.text(source)) != null;
    } else false;
}

/// Whether the name is that of a function for a resource of CoreWeave, which is in no module.
fn is_coreweave_function(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "coreweave_");
}

/// Whether the text ends inside a name, as before the `aws` of `my_aws.` and of `a.aws.`, which are other modules.
fn ends_with_name(text: []const u8) bool {
    if (text.len == 0) return false;
    const last = text[text.len - 1];
    return last == '.' or last == '_' or !std.ascii.isAscii(last) or std.ascii.isAlphanumeric(last);
}
