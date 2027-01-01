//! Who can use a bucket of CoreWeave: `coreweave.object_storage_bucket_policy`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("../checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const object_storage = @import("object_storage.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Stringify = std.json.Stringify;
const Writer = std.Io.Writer;
const text_module = dique.text;

/// A dict from a text to a list of texts.
const Lists = alondra.Dict([]const u8, []const []const u8);

/// `CW` is for the users of CoreWeave's console, and `AWS` for those of a SAML provider.
const principal_types = [_][]const u8{ "CW", "AWS" };

/// What the ARN of a principal has after the organization.
const principal_sources = [_][]const u8{ "coreweave/", "saml/", "role/" };

/// What a condition operator can start with, for a key that has several values.
const set_operators = [_][]const u8{ "ForAnyValue:", "ForAllValues:" };

const ConditionOperator = enum {
    IpAddress,
    IpAddressIfExists,
    NotIpAddress,
    NotIpAddressIfExists,
    StringEquals,
    StringNotEquals,
    StringLike,
    StringNotLike,
    StringEqualsIgnoreCase,
    StringNotEqualsIgnoreCase,
    Bool,
    BoolIfExists,
    Null,
};

/// For the statements of a bucket policy and of an organization access policy.
pub const ObjectStoragePolicyEffect = enum { Allow, Deny };

/// One rule of a bucket policy.
pub const BucketPolicyStatement = struct {
    sid: ?[]const u8 = null,
    effect: ObjectStoragePolicyEffect,
    /// From the type of a principal, `CW` or `AWS`, to ARNs or `*`.
    principal: Lists,
    /// Such as `s3:GetObject`.
    action: []const []const u8,
    /// The ARNs of buckets and objects, such as `arn:aws:s3:::files/*`.
    resource: []const []const u8,
    /// From an operator, such as `StringEquals`, to a dict from a condition key to its values.
    condition: alondra.Dict([]const u8, Lists) = .{ .entries = &.{} },

    pub const rules = .{
        .sid = rules_module.not_empty,
        .action = Rule{ .format = .{ .is_valid = is_action, .description = "an action such as s3:GetObject" } },
        .resource = Rule{ .format = .{ .is_valid = is_resource, .description = "an ARN such as arn:aws:s3:::files/*" } },
    };

    fn check(statement: BucketPolicyStatement, scope: Scope) Error!void {
        if (statement.action.len == 0) return scope.refuse("action", "the statement needs an action", .{});
        if (statement.resource.len == 0) return scope.refuse("resource", "the statement needs a resource", .{});
        try statement.check_principal(scope);
        for (statement.condition.entries) |entry| try check_condition(scope, entry.key, entry.value);
        if (statement.effect == .Allow and statement.is_for_everyone() and statement.condition.entries.len == 0) return scope.refuse("condition", "the principal \"*\" is everyone on the internet. Limit it with a condition, such as {{\"StringEquals\": {{\"cw:PrincipalOrgID\": [...]}}}}", .{});
    }

    fn check_principal(statement: BucketPolicyStatement, scope: Scope) Error!void {
        if (statement.principal.entries.len == 0) return scope.refuse("principal", "the statement needs a principal", .{});
        for (statement.principal.entries) |entry| {
            if (!checks.is_one_of(entry.key, &principal_types)) return scope.refuse("principal", "\"{s}\" is not a type of principal: CW or AWS", .{entry.key});
            if (entry.value.len == 0) return scope.refuse("principal", "the list of {s} is empty", .{entry.key});
            for (entry.value) |principal| {
                if (!is_principal(principal)) return scope.refuse("principal", "\"{s}\" is not \"*\" or an ARN such as arn:aws:iam::<organization>:coreweave/<user>", .{principal});
            }
        }
    }

    fn is_for_everyone(statement: BucketPolicyStatement) bool {
        for (statement.principal.entries) |entry| {
            if (checks.is_one_of("*", entry.value)) return true;
        }
        return false;
    }
};

/// The one policy of a bucket.
pub const ObjectStorageBucketPolicy = struct {
    bucket: alondra.Handle(object_storage.ObjectStorageBucket),
    statement: []const BucketPolicyStatement,

    pub const rules = .{ .statement = Rule{ .non_empty = "the policy needs a statement" } };

    pub const key: Key = .{ .fields = &.{"bucket"} };
    pub const parent = "bucket";

    pub fn check(policy: ObjectStorageBucketPolicy, scope: Scope) Error!void {
        for (policy.statement, 0..) |statement, index| try statement.check(scope.at(.{ .list = "statement", .index = index }));
        try checks.refuse_repeated_field(scope, "statement", policy.statement, "sid");
        const bytes = count_bytes(policy.statement);
        if (bytes > limits.object_storage_bucket_policy_bytes_max) return scope.refuse("statement", "the JSON has {d} bytes, and the limit is {d}", .{ bytes, limits.object_storage_bucket_policy_bytes_max });
    }
};

fn check_condition(scope: Scope, operator: []const u8, values: Lists) Error!void {
    if (!is_operator(operator)) return scope.refuse("condition", "\"{s}\" is not an operator of CoreWeave, such as StringEquals", .{operator});
    if (values.entries.len == 0) return scope.refuse("condition", "{s} has no condition key", .{operator});
    for (values.entries) |entry| {
        if (!rules_module.is_not_empty(entry.key)) return scope.refuse("condition", "a condition key of {s} is empty, has a control character, or is not UTF-8", .{operator});
        if (entry.value.len == 0) return scope.refuse("condition", "{s} has no value for {s}", .{ operator, entry.key });
        for (entry.value) |value| {
            if (text_module.count_characters(value) == null) return scope.refuse("condition", "a value of {s} has a control character, or is not UTF-8", .{entry.key});
        }
    }
}

fn is_operator(text: []const u8) bool {
    var name = text;
    for (set_operators) |prefix| name = std.mem.cutPrefix(u8, text, prefix) orelse name;
    return std.meta.stringToEnum(ConditionOperator, name) != null;
}

/// Whether the text is `*` or an action of S3. A bucket policy cannot have the actions `cwobject:`.
fn is_action(text: []const u8) bool {
    if (std.mem.eql(u8, text, "*")) return true;
    const action = std.mem.cutPrefix(u8, text, "s3:") orelse return false;
    return action.len > 0 and text_module.has_only(action, std.ascii.isAlphanumeric, "*?");
}

fn is_resource(text: []const u8) bool {
    const path = std.mem.cutPrefix(u8, text, "arn:aws:s3:::") orelse return false;
    return rules_module.is_not_empty(path);
}

/// Whether the text is `*` or has the form `arn:aws:iam::<organization>:<source>/<rest>`.
fn is_principal(text: []const u8) bool {
    if (std.mem.eql(u8, text, "*")) return true;
    if (text_module.count_characters(text) == null) return false;
    const rest = std.mem.cutPrefix(u8, text, "arn:aws:iam::") orelse return false;
    const organization, const path = std.mem.cutScalar(u8, rest, ':') orelse return false;
    if (organization.len == 0) return false;
    for (principal_sources) |source| {
        if (std.mem.cutPrefix(u8, path, source)) |name| return name.len > 0;
    }
    return false;
}

fn count_bytes(statements: []const BucketPolicyStatement) usize {
    var buffer: [256]u8 = undefined;
    var counter: Writer.Discarding = .init(&buffer);
    // The writer keeps nothing, so it always has space.
    write(statements, &counter.writer) catch unreachable;
    return @intCast(counter.fullCount());
}

/// Writes the JSON text of the policy with no white space between its parts.
fn write(statements: []const BucketPolicyStatement, writer: *Writer) Writer.Error!void {
    var json: Stringify = .{ .writer = writer };
    try json.beginObject();
    try write_member(&json, "Version", "2012-10-17");
    try json.objectField("Statement");
    try json.beginArray();
    for (statements) |statement| try write_statement(&json, statement);
    try json.endArray();
    try json.endObject();
}

fn write_statement(json: *Stringify, statement: BucketPolicyStatement) Writer.Error!void {
    try json.beginObject();
    if (statement.sid) |sid| try write_member(json, "Sid", sid);
    try write_member(json, "Effect", statement.effect);
    try json.objectField("Principal");
    try write_lists(json, statement.principal);
    try write_member(json, "Action", statement.action);
    try write_member(json, "Resource", statement.resource);
    if (statement.condition.entries.len > 0) {
        try json.objectField("Condition");
        try json.beginObject();
        for (statement.condition.entries) |entry| {
            try json.objectField(entry.key);
            try write_lists(json, entry.value);
        }
        try json.endObject();
    }
    try json.endObject();
}

fn write_lists(json: *Stringify, lists: Lists) Writer.Error!void {
    try json.beginObject();
    for (lists.entries) |entry| try write_member(json, entry.key, entry.value);
    try json.endObject();
}

fn write_member(json: *Stringify, name: []const u8, value: anytype) Writer.Error!void {
    try json.objectField(name);
    try json.write(value);
}

test "the JSON text of a policy" {
    const statements = [_]BucketPolicyStatement{
        .{ .sid = "read", .effect = .Allow, .principal = .{ .entries = &.{.{ .key = "CW", .value = &.{"*"} }} }, .action = &.{"s3:GetObject"}, .resource = &.{"arn:aws:s3:::files/*"}, .condition = .{ .entries = &.{.{ .key = "StringEquals", .value = .{ .entries = &.{.{ .key = "cw:PrincipalOrgID", .value = &.{"a"} }} } }} } },
        .{ .effect = .Deny, .principal = .{ .entries = &.{.{ .key = "AWS", .value = &.{"*"} }} }, .action = &.{"s3:*"}, .resource = &.{"arn:aws:s3:::files"} },
    };
    const expected =
        \\{"Version":"2012-10-17","Statement":[{"Sid":"read","Effect":"Allow","Principal":{"CW":["*"]},"Action":["s3:GetObject"],"Resource":["arn:aws:s3:::files/*"],"Condition":{"StringEquals":{"cw:PrincipalOrgID":["a"]}}},
    ++
        \\{"Effect":"Deny","Principal":{"AWS":["*"]},"Action":["s3:*"],"Resource":["arn:aws:s3:::files"]}]}
    ;
    var buffer: [512]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write(&statements, &writer);
    try std.testing.expectEqualStrings(expected, writer.buffered());
    try std.testing.expectEqual(expected.len, count_bytes(&statements));
}

test "actions, resources, principals and operators" {
    for ([_][]const u8{ "*", "s3:*", "s3:Get?bject" }) |text| try std.testing.expect(is_action(text));
    for ([_][]const u8{ "", "s3:", "cwobject:CreateAccessKey", "s3:Get Object" }) |text| try std.testing.expect(!is_action(text));
    for ([_][]const u8{ "arn:aws:s3:::files", "arn:aws:s3:::*" }) |text| try std.testing.expect(is_resource(text));
    for ([_][]const u8{ "", "*", "files", "arn:aws:s3:::", "arn:aws:s3:::a\n" }) |text| try std.testing.expect(!is_resource(text));
    for ([_][]const u8{ "*", "arn:aws:iam::a1:coreweave/u", "arn:aws:iam::a1:saml/u", "arn:aws:iam::a1:role/https://issuer.example.com:u", "arn:aws:iam::static:role/static/inventory" }) |text| try std.testing.expect(is_principal(text));
    for ([_][]const u8{ "", "u", "arn:aws:iam::a1:user/u", "arn:aws:iam::a1:coreweave/", "arn:aws:iam:::coreweave/u", "arn:aws:iam::a1", "arn:aws:iam::a1:saml/\n" }) |text| try std.testing.expect(!is_principal(text));
    for ([_][]const u8{ "StringEquals", "ForAnyValue:StringLike", "ForAllValues:StringEquals", "Null" }) |text| try std.testing.expect(is_operator(text));
    for ([_][]const u8{ "", "stringEquals", "DateLessThan", "ForAnyValue:", "ForAnyValue:ForAllValues:StringLike" }) |text| try std.testing.expect(!is_operator(text));
}
