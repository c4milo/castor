//! Finds the calls in a file that declare a resource. Their names can end like that of a secret, such as
//! `aws.secrets_manager_secret`, and they are no secret.
const std = @import("std");
const resource = @import("resources/resource.zig");
const source_tokens = @import("source_tokens.zig");

const Token = source_tokens.Token;
const Tokens = source_tokens.Tokens;

/// The module with the functions for the resources of AWS.
const aws_module = "aws";

/// Whether the token is the name of a variable for a resource, as in `key_secret = aws.secrets_manager_secret(`. The resource
/// is no secret.
pub fn is_resource_name(source: []const u8, token: Token) bool {
    if (token.kind != .name) return false;
    var tokens: Tokens = .{ .source = source, .position = token.end };
    const equals = tokens.next() orelse return false;
    var function = tokens.next() orelse return false;
    const is_in_module = function.is_name(source, aws_module);
    if (is_in_module) {
        const dot = tokens.next() orelse return false;
        if (!std.mem.eql(u8, dot.text(source), ".")) return false;
        function = tokens.next() orelse return false;
    }
    const bracket = tokens.next() orelse return false;
    const is_call = equals.kind == .equals and bracket.kind == .open and source[bracket.start] == '(';
    return is_call and if (is_in_module) is_aws_function(function.text(source)) else is_plain_function(function.text(source));
}

/// Whether the name is that of a function for a resource of castor, as in `aws.vpc` or `coreweave_networking_vpc`.
pub fn is_resource_function(source: []const u8, name: Token) bool {
    const before = source[0..name.start];
    if (!std.mem.endsWith(u8, before, ".")) return is_plain_function(name.text(source));
    const module = std.mem.cutSuffix(u8, before, aws_module ++ ".") orelse return false;
    return !ends_with_name(module) and is_aws_function(name.text(source));
}

/// Whether the module `aws` has this function for a resource. Another name can be one with a secret in its arguments, such as
/// `aws.secret`.
fn is_aws_function(name: []const u8) bool {
    return resource.find_in_module(name) != null;
}

/// Whether the name is that of a function for a resource of CoreWeave or Redfish, which are in no module.
fn is_plain_function(name: []const u8) bool {
    return std.mem.startsWith(u8, name, "coreweave_") or std.mem.startsWith(u8, name, "redfish_");
}

/// Whether the text ends inside a name, as before the `aws` of `my_aws.` and of `a.aws.`, which are other modules.
fn ends_with_name(text: []const u8) bool {
    if (text.len == 0) return false;
    const last = text[text.len - 1];
    return last == '.' or last == '_' or !std.ascii.isAscii(last) or std.ascii.isAlphanumeric(last);
}
