//! The lifecycle rules of a bucket: when S3 moves an object to a cheaper storage class, and when it deletes one.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const object_filter = @import("s3_object_filter.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

const expiration_days_rule: Rule = .{ .range = limits.lifecycle_expiration_days };
const transition_days_rule: Rule = .{ .range = limits.lifecycle_transition_days };
const versions_rule: Rule = .{ .range = limits.lifecycle_noncurrent_versions };

/// The storage classes that a rule can move an object to. An object moves only to a class after its own in this list.
pub const TransitionStorageClass = enum {
    STANDARD_IA,
    INTELLIGENT_TIERING,
    ONEZONE_IA,
    GLACIER_IR,
    GLACIER,
    DEEP_ARCHIVE,

    /// The days that an object must stay in the class before the same rule moves it again.
    fn storage_days_min(class: TransitionStorageClass) u32 {
        return switch (class) {
            .INTELLIGENT_TIERING => 0,
            .STANDARD_IA, .ONEZONE_IA => 30,
            .GLACIER_IR, .GLACIER => 90,
            // No rule moves an object out of it.
            .DEEP_ARCHIVE => unreachable,
        };
    }

    fn can_move_to(class: TransitionStorageClass, next: TransitionStorageClass) bool {
        if (class == .ONEZONE_IA and next == .GLACIER_IR) return false;
        return @intFromEnum(class) < @intFromEnum(next);
    }
};

pub const Transition = struct {
    storage_class: TransitionStorageClass,
    /// The days since S3 got the object.
    transition_in_days: u32,

    pub const rules = .{ .transition_in_days = transition_days_rule };
};

/// For the versions of an object that a newer version replaced.
pub const NoncurrentVersionTransition = struct {
    storage_class: TransitionStorageClass,
    /// The days since a newer version replaced this one.
    transition_in_days: u32,
    /// The newest of these versions, which the transition leaves where they are.
    newer_noncurrent_versions: ?u32 = null,

    pub const rules = .{ .transition_in_days = transition_days_rule, .newer_noncurrent_versions = versions_rule };
};

/// Deletes the versions of an object that a newer version replaced.
pub const NoncurrentVersionExpiration = struct {
    /// The days since a newer version replaced this one.
    noncurrent_days: u32,
    /// The newest of these versions, which S3 keeps.
    newer_noncurrent_versions: ?u32 = null,

    pub const rules = .{ .noncurrent_days = expiration_days_rule, .newer_noncurrent_versions = versions_rule };
};

/// Deletes the parts of an upload that nobody completed.
pub const AbortIncompleteMultipartUpload = struct {
    days_after_initiation: u32,

    pub const rules = .{ .days_after_initiation = Rule{ .range = limits.lifecycle_upload_days } };
};

pub const LifecycleRule = struct {
    id: ?[]const u8 = null,
    status: object_filter.RuleStatus = .Enabled,
    /// The start of the keys of the objects. A rule without a filter is for every object.
    prefix: ?[]const u8 = null,
    /// An object needs all of them.
    tag_filters: scope_module.Tags = scope_module.no_tags,
    /// In bytes. An object of exactly this size does not match.
    object_size_greater_than: ?u64 = null,
    object_size_less_than: ?u64 = null,
    transitions: []const Transition = &.{},
    expiration_in_days: ?u32 = null,
    /// Whether S3 removes a delete marker that has no versions behind it.
    expired_object_delete_marker: bool = false,
    noncurrent_version_transitions: []const NoncurrentVersionTransition = &.{},
    noncurrent_version_expiration: ?NoncurrentVersionExpiration = null,
    abort_incomplete_multipart_upload: ?AbortIncompleteMultipartUpload = null,

    pub const rules = .{
        .id = object_filter.id_rule,
        .prefix = object_filter.key_rule,
        .object_size_greater_than = Rule.custom,
        .object_size_less_than = Rule.custom,
        .expiration_in_days = expiration_days_rule,
    };

    /// `scope` is that of the element.
    fn check(rule: LifecycleRule, scope: Scope, has_versioning: bool) Error!void {
        if (!rule.has_action()) return scope.fail("the rule needs an action, such as transitions or expiration_in_days", .{});
        try rule.check_filters(scope);
        if (rule.expired_object_delete_marker and rule.expiration_in_days != null) return scope.refuse_with_headline("expired_object_delete_marker", "S3 does not take expired_object_delete_marker together with expiration_in_days", "S3 does not take it together with expiration_in_days", .{});
        if (!has_versioning) try rule.check_no_versions(scope);
        try check_transitions(scope, "transitions", rule.transitions);
        try check_expiration(scope, "expiration_in_days", rule.expiration_in_days, rule.transitions);
        try check_transitions(scope, "noncurrent_version_transitions", rule.noncurrent_version_transitions);
        const expiration = rule.noncurrent_version_expiration orelse return;
        try check_expiration(scope.at(.{ .list = "noncurrent_version_expiration" }), "noncurrent_days", expiration.noncurrent_days, rule.noncurrent_version_transitions);
    }

    fn has_action(rule: LifecycleRule) bool {
        return rule.transitions.len > 0 or rule.expiration_in_days != null or rule.expired_object_delete_marker or
            rule.noncurrent_version_transitions.len > 0 or rule.noncurrent_version_expiration != null or rule.abort_incomplete_multipart_upload != null;
    }

    fn check_filters(rule: LifecycleRule, scope: Scope) Error!void {
        try object_filter.check_tag_filters(scope, rule.tag_filters);
        try rule.check_prefix_only(scope);
        try check_size(scope, "object_size_greater_than", rule.object_size_greater_than, 0);
        try check_size(scope, "object_size_less_than", rule.object_size_less_than, 1);
        const least = rule.object_size_greater_than orelse return;
        const most = rule.object_size_less_than orelse return;
        if (least >= most) return scope.refuse("object_size_greater_than", "{d} is not less than object_size_less_than, which is {d}", .{ least, most });
    }

    /// Two actions are for something that has no tags and no size, so S3 takes only a prefix for them.
    fn check_prefix_only(rule: LifecycleRule, scope: Scope) Error!void {
        const action = if (rule.abort_incomplete_multipart_upload != null) "abort_incomplete_multipart_upload" else if (rule.expired_object_delete_marker) "expired_object_delete_marker" else return;
        const filter = if (rule.tag_filters.entries.len > 0) "tag_filters" else if (rule.object_size_greater_than != null) "object_size_greater_than" else if (rule.object_size_less_than != null) "object_size_less_than" else return;
        scope.mistake.headline.print("S3 does not take {s} together with {s}", .{ filter, action });
        return scope.refuse(filter, "S3 does not take it together with {s}", .{action});
    }

    /// Without versioning, these actions do nothing.
    fn check_no_versions(rule: LifecycleRule, scope: Scope) Error!void {
        const parameter = if (rule.noncurrent_version_transitions.len > 0)
            "noncurrent_version_transitions"
        else if (rule.noncurrent_version_expiration != null)
            "noncurrent_version_expiration"
        else if (rule.expired_object_delete_marker)
            "expired_object_delete_marker"
        else
            return;
        return scope.refuse(parameter, "it has no effect without versioning. Set versioning = \"Enabled\" for the bucket", .{});
    }
};

pub fn check_rules(scope: Scope, rules: []const LifecycleRule, has_versioning: bool) Error!void {
    const list = "lifecycle_rules";
    try object_filter.check_ids(scope, list, rules);
    for (rules, 0..) |rule, index| try rule.check(scope.at(.{ .list = list, .index = index }), has_versioning);
}

fn check_size(scope: Scope, parameter: []const u8, size: ?u64, min: u64) Error!void {
    const bytes = size orelse return;
    if (bytes < min or bytes > limits.object_size_bytes_max) return scope.refuse(parameter, "{d} is not between {d} and {d}", .{ bytes, min, limits.object_size_bytes_max });
}

/// Compares each pair of transitions in the order of their days. S3 ignores their order in the list.
fn check_transitions(scope: Scope, list: []const u8, transitions: anytype) Error!void {
    for (transitions, 0..) |transition, index| {
        for (transitions[0..index], 0..) |other, other_index| {
            const is_after = transition.transition_in_days >= other.transition_in_days;
            const first, const second = if (is_after) .{ other, transition } else .{ transition, other };
            const element = scope.at(.{ .list = list, .index = if (is_after) index else other_index });
            try check_pair(element, first, second);
        }
    }
}

/// `scope` is that of the transition `second`.
fn check_pair(scope: Scope, first: anytype, second: @TypeOf(first)) Error!void {
    const class = first.storage_class;
    const next = second.storage_class;
    if (class == next) return scope.refuse("storage_class", "another transition of the rule moves the objects to {t} already", .{class});
    if (!class.can_move_to(next)) return scope.refuse("storage_class", "S3 cannot move an object from {t}, where the rule moves it after {d} days, to {t}", .{ class, first.transition_in_days, next });
    // S3 does one action for an object on one day.
    const days_min = first.transition_in_days + @max(class.storage_days_min(), 1);
    if (second.transition_in_days >= days_min) return;
    scope.mistake.note.print("the rule moves the objects to {t} after {d} days", .{ class, first.transition_in_days });
    scope.mistake.help.print("Move them to {t} after {d} days or more", .{ next, days_min });
    return scope.refuse("transition_in_days", "{d} is too early. The rule moves the objects to {t} after {d} days, and to {t} after {d} days or more", .{ second.transition_in_days, class, first.transition_in_days, next, days_min });
}

fn check_expiration(scope: Scope, parameter: []const u8, expiration: ?u32, transitions: anytype) Error!void {
    const days = expiration orelse return;
    for (transitions) |transition| {
        if (days > transition.transition_in_days) continue;
        return scope.refuse(parameter, "{d} is not after the transition to {t}, which is after {d} days", .{ days, transition.storage_class, transition.transition_in_days });
    }
}

test "the storage classes that an object can move to" {
    const Class = TransitionStorageClass;
    const allowed: std.EnumArray(Class, []const Class) = .init(.{
        .STANDARD_IA = &.{ .INTELLIGENT_TIERING, .ONEZONE_IA, .GLACIER_IR, .GLACIER, .DEEP_ARCHIVE },
        .INTELLIGENT_TIERING = &.{ .ONEZONE_IA, .GLACIER_IR, .GLACIER, .DEEP_ARCHIVE },
        .ONEZONE_IA = &.{ .GLACIER, .DEEP_ARCHIVE },
        .GLACIER_IR = &.{ .GLACIER, .DEEP_ARCHIVE },
        .GLACIER = &.{.DEEP_ARCHIVE},
        .DEEP_ARCHIVE = &.{},
    });
    for (std.enums.values(Class)) |class| {
        for (std.enums.values(Class)) |next| {
            const is_allowed = std.mem.findScalar(Class, allowed.get(class), next) != null;
            try std.testing.expectEqual(is_allowed, class.can_move_to(next));
        }
    }
}
