//! Who can use the object storage of an organization: `coreweave_object_storage_access_key` and
//! `coreweave_object_storage_organization_access_policy`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");
const Effect = @import("bucket_policy.zig").ObjectStoragePolicyEffect;

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const text_module = dique.text;

/// The starts of the names that a file cannot give an attribute. CoreWeave keeps the first three for itself, and castor
/// the last.
const reserved_attribute_prefixes = [_][]const u8{ "cw-", "role", "groups", "castor-" };

/// What the short name of a principal starts with: a user of CoreWeave's console, and one of an identity provider.
const principal_sources = [_][]const u8{ "coreweave/", "role/" };

const global_action_prefix = "cwobject:";
const global_action = "s3:ListAllMyBuckets";

/// A key for the S3 API. It belongs to the person or the service whose token castor uses.
pub const ObjectStorageAccessKey = struct {
    /// CoreWeave has no name for a key. castor keeps this one in the attribute `castor-name`.
    name: []const u8,
    /// The seconds until the key expires. 0 is a key that never does.
    duration_seconds: u32,
    /// What the policies can ask about the key.
    attributes: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .format = .{ .is_valid = is_name, .description = name_description } },
        .duration_seconds = Rule.any,
    };

    const name_description = std.fmt.comptimePrint("a name with 1 to {d} letters, digits, hyphens, underscores and dots, and a letter or a digit at each end", .{limits.access_key_attribute_characters_max});

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(access_key: ObjectStorageAccessKey, scope: Scope) Error!void {
        const entries = access_key.attributes.entries;
        try checks.check_count(scope, "attributes", entries.len, limits.access_key_attributes_max, "attributes");
        for (entries) |entry| {
            if (!is_attribute(entry.key)) return scope.refuse("attributes", "\"{s}\" is not " ++ attribute_description, .{entry.key});
            if (is_reserved(entry.key)) return scope.refuse("attributes", "castor or CoreWeave keeps names such as \"{s}\"", .{entry.key});
            if (entry.value.len > 0 and !is_name(entry.value)) return scope.refuse("attributes", "the value of {s} is not empty and not " ++ name_description, .{entry.key});
        }
    }

    const attribute_description = std.fmt.comptimePrint("the name of an attribute: 1 to {d} lowercase letters, digits and hyphens, with a letter or a digit at each end", .{limits.access_key_attribute_characters_max});
};

/// One rule of an organization access policy.
pub const OrganizationAccessPolicyStatement = struct {
    name: []const u8,
    effect: Effect,
    /// Such as `s3:GetObject` or `cwobject:CreateAccessKey`.
    actions: []const []const u8,
    /// The names of buckets and objects, such as `files` and `files/*`, and no ARNs.
    resources: []const []const u8,
    /// `*`, or names such as `coreweave/<user>` and `role/<name>`.
    principals: []const []const u8,

    pub const rules = .{
        .name = rules_module.not_empty,
        .actions = Rule{ .format = .{ .is_valid = is_action, .description = "an action such as s3:GetObject or cwobject:CreateAccessKey" } },
        .resources = Rule{ .format = .{ .is_valid = is_resource, .description = "the name of a bucket such as files, or files/* for its objects. An organization access policy takes no ARN" } },
        .principals = Rule{ .format = .{ .is_valid = is_principal, .description = "\"*\", or a name such as coreweave/<user> or role/<name>. An organization access policy takes no ARN" } },
    };

    fn check(statement: OrganizationAccessPolicyStatement, scope: Scope) Error!void {
        if (statement.actions.len == 0) return scope.refuse("actions", "the statement needs an action", .{});
        if (statement.resources.len == 0) return scope.refuse("resources", "the statement needs a resource", .{});
        if (statement.principals.len == 0) return scope.refuse("principals", "the statement needs a principal", .{});
        if (checks.is_one_of("*", statement.resources)) return;
        for (statement.actions) |action| {
            if (is_global(action)) return scope.refuse("resources", "{s} is not for one bucket, so it needs [\"*\"]", .{action});
        }
    }
};

/// What the principals of an organization can do in all its buckets.
pub const ObjectStorageOrganizationAccessPolicy = struct {
    name: []const u8,
    statements: []const OrganizationAccessPolicyStatement,

    pub const rules = .{ .name = rules_module.not_empty, .statements = Rule{ .non_empty = "the policy needs a statement" } };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(policy: ObjectStorageOrganizationAccessPolicy, scope: Scope) Error!void {
        for (policy.statements, 0..) |statement, index| try statement.check(scope.at(.{ .list = "statements", .index = index }));
        try checks.refuse_repeated_field(scope, "statements", policy.statements, "name");
        var count: usize = 1;
        var others = scope.resources.all(ObjectStorageOrganizationAccessPolicy);
        while (others.next()) |_| count += 1;
        if (count > limits.organization_access_policies_max) return scope.fail("an organization has {d} policies or fewer", .{limits.organization_access_policies_max});
    }
};

/// Whether the text can be the value of a label in Kubernetes, other than an empty one.
fn is_name(text: []const u8) bool {
    return text.len <= limits.access_key_attribute_characters_max and rules_module.has_alphanumeric_ends(text) and text_module.has_only(text, std.ascii.isAlphanumeric, "-_.");
}

fn is_attribute(text: []const u8) bool {
    return text.len <= limits.access_key_attribute_characters_max and rules_module.is_lowercase_label(text);
}

fn is_reserved(attribute: []const u8) bool {
    for (reserved_attribute_prefixes) |prefix| {
        if (std.mem.startsWith(u8, attribute, prefix)) return true;
    }
    return false;
}

fn is_action(text: []const u8) bool {
    const name = std.mem.cutPrefix(u8, text, "s3:") orelse std.mem.cutPrefix(u8, text, global_action_prefix) orelse return false;
    return name.len > 0 and text_module.has_only(name, std.ascii.isAlphanumeric, "*?");
}

/// Whether the action is one that no single bucket has.
fn is_global(action: []const u8) bool {
    return std.mem.startsWith(u8, action, global_action_prefix) or std.mem.eql(u8, action, global_action);
}

fn is_resource(text: []const u8) bool {
    return rules_module.is_not_empty(text) and !std.mem.startsWith(u8, text, "arn:");
}

fn is_principal(text: []const u8) bool {
    if (std.mem.eql(u8, text, "*")) return true;
    if (text_module.count_characters(text) == null) return false;
    for (principal_sources) |source| {
        if (std.mem.cutPrefix(u8, text, source)) |name| return name.len > 0;
    }
    return false;
}

test "actions, resources and principals" {
    for ([_][]const u8{ "s3:*", "s3:GetObject", "cwobject:*", "cwobject:CreateAccessKey" }) |text| try std.testing.expect(is_action(text));
    for ([_][]const u8{ "", "*", "s3:", "cwobject:", "iam:Get", "s3:Get Object" }) |text| try std.testing.expect(!is_action(text));
    for ([_][]const u8{ "*", "files", "files/*" }) |text| try std.testing.expect(is_resource(text));
    for ([_][]const u8{ "", "arn:aws:s3:::files", "a\n" }) |text| try std.testing.expect(!is_resource(text));
    for ([_][]const u8{ "*", "coreweave/u", "role/Admin", "role/https://issuer.example.com:u" }) |text| try std.testing.expect(is_principal(text));
    for ([_][]const u8{ "", "u", "coreweave/", "role/", "arn:aws:iam::a1:coreweave/u", "role/\n" }) |text| try std.testing.expect(!is_principal(text));
}
