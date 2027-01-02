//! What the rules of a bucket share: their IDs, and the filters that choose the objects of a rule.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

/// Whether S3 applies the rule.
pub const RuleStatus = enum { Enabled, Disabled };

pub const id_rule: Rule = .{ .text = .{ .characters_max = limits.bucket_rule_id_characters_max } };
/// For the start of the key of an object, and for a whole key.
pub const key_rule: Rule = .{ .format = .{ .is_valid = is_key, .description = std.fmt.comptimePrint("a text in UTF-8 of 1 to {d} bytes, without control characters", .{limits.object_key_bytes_max}) } };

pub fn is_key(text: []const u8) bool {
    return text.len > 0 and text.len <= limits.object_key_bytes_max and text_module.count_characters(text) != null;
}

/// Refuses two rules of one list with the same ID.
pub fn check_ids(scope: Scope, list: []const u8, rules: anytype) Error!void {
    for (rules, 0..) |rule, index| {
        const id = rule.id orelse continue;
        for (rules[0..index], 0..) |earlier, earlier_index| {
            if (!std.mem.eql(u8, id, earlier.id orelse continue)) continue;
            return scope.at(.{ .list = list, .index = index }).refuse("id", "\"{s}\" is the ID of {s}[{d}] already", .{ id, list, earlier_index });
        }
    }
}

/// The tags of an object can have the keys that castor keeps for itself on a resource, such as `castor:name`.
pub fn check_tag_filters(scope: Scope, tags: scope_module.Tags) Error!void {
    const parameter = "tag_filters";
    if (tags.entries.len > limits.object_tags_max) return scope.refuse(parameter, "{d} tags are more than {d}, the most for an object", .{ tags.entries.len, limits.object_tags_max });
    for (tags.entries) |tag| try checks.check_tag_text(scope, parameter, tag);
}

test "the keys of objects" {
    for ([_][]const u8{ "logs/", "a b", "\u{e9}" ** 512 }) |text| try std.testing.expect(is_key(text));
    for ([_][]const u8{ "", "a\n", "\xff", "a" ** 1025, "\u{e9}" ** 513 }) |text| try std.testing.expect(!is_key(text));
}
