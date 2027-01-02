//! `aws.s3_bucket_policy`: who may do what with a bucket and its objects, also from another account.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const policy_document = @import("policy_document.zig");
const s3_bucket = @import("s3_bucket.zig");
const scope_module = @import("../scope.zig");
const statement_module = @import("statement.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Statement = statement_module.Statement;

const arn_bytes_max = 32 + limits.bucket_name_characters_max;

/// AWS::S3::BucketPolicy
pub const S3BucketPolicy = struct {
    bucket: alondra.Handle(s3_bucket.S3Bucket),
    statements: []const Statement,

    pub const rules = .{ .statements = Rule{ .non_empty = "the policy needs a statement" } };

    /// A bucket has one policy at most.
    pub const key: Key = .{ .fields = &.{"bucket"} };
    pub const parent = "bucket";

    pub fn check(policy: S3BucketPolicy, scope: Scope) Error!void {
        const partition = location.partition_of(scope.resources, location.of(scope.resources, policy).account);
        var buffer: [arn_bytes_max]u8 = undefined;
        // The name of a bucket has a limit, and the longest partition is short.
        const arn = std.fmt.bufPrint(&buffer, "arn:{t}:s3:::{s}", .{ partition, scope.resources.get(policy.bucket).name }) catch unreachable;
        for (policy.statements, 0..) |statement, index| {
            const element = scope.at(.{ .list = "statements", .index = index });
            try check_statement(element, statement, policy.statements[0..index]);
            try check_resources(element, "resources", statement.resources, arn);
            try check_resources(element, "not_resources", statement.not_resources, arn);
            if (statement.is_unconditional_for_everybody()) try check_public(element, statement, arn, scope.resources.get(policy.bucket));
        }
        const bytes = policy_document.count(scope.resources, policy.statements).bytes;
        if (bytes > limits.bucket_policy_bytes_max) return scope.refuse("statements", "the JSON has {d} bytes, and the limit is {d}", .{ bytes, limits.bucket_policy_bytes_max });
    }
};

fn check_statement(scope: Scope, statement: Statement, earlier: []const Statement) Error!void {
    try statement.check_form(scope, earlier);
    try statement.check_resources(scope);
    if (!statement.has_principal()) return scope.fail("the statement needs principals or principal_service", .{});
    for (statement.principals, 0..) |principal, index| {
        if (principal.kind() == .Federated) return scope.at(.{ .list = "principals", .index = index }).fail("only assume_role_policy takes a provider. Name the role that its users assume", .{});
    }
    try check_actions(scope, "actions", statement.actions);
    try check_actions(scope, "not_actions", statement.not_actions);
}

/// A BMC and a browser have no credentials, so a condition about the address is the one that helps them.
const add_conditions = "Add conditions that say who, as in {\"IpAddress\": {\"aws:SourceIp\": [\"203.0.113.10/32\"]}}";
const public_help = add_conditions ++ ", or allow only s3:GetObject for objects, such as arn:aws:s3:::example-files/*";
const blocked_help = add_conditions ++ ", or let everybody download the objects with public_access_block_configuration = PublicAccessBlockConfiguration(block_public_policy = False, restrict_public_buckets = False) in aws.s3_bucket";

/// Everybody on the internet can only read objects, and only when the file also turns off the block of S3.
fn check_public(scope: Scope, statement: Statement, bucket_arn: []const u8, bucket: s3_bucket.S3Bucket) Error!void {
    if (!only_reads_objects(statement, bucket_arn)) return scope.fail_with_help(public_help, statement_module.everybody_problem ++ ", so without conditions the statement can allow only s3:GetObject, for objects", .{});
    const block = bucket.public_access_block_configuration orelse s3_bucket.PublicAccessBlockConfiguration{};
    if (block.allows_public_policy()) return;
    return scope.fail_with_help(blocked_help, statement_module.everybody_problem ++ ", and the bucket {s} blocks public access", .{bucket.name});
}

fn only_reads_objects(statement: Statement, bucket_arn: []const u8) bool {
    for (statement.actions) |action| if (!std.ascii.eqlIgnoreCase(action, "s3:GetObject")) return false;
    // The ARN of an object starts with that of its bucket, and is longer.
    for (statement.resources) |resource| if (resource.len == bucket_arn.len) return false;
    return statement.actions.len > 0 and statement.resources.len > 0;
}

fn check_actions(scope: Scope, parameter: []const u8, actions: []const []const u8) Error!void {
    for (actions) |action| {
        if (std.mem.eql(u8, action, "*") or std.ascii.startsWithIgnoreCase(action, "s3:")) continue;
        return scope.refuse(parameter, "\"{s}\" does not start with s3:, as in s3:GetObject", .{action});
    }
}

/// Refuses a resource that is neither the bucket nor some of its objects.
fn check_resources(scope: Scope, parameter: []const u8, resources: []const []const u8, bucket_arn: []const u8) Error!void {
    for (resources) |resource| {
        if (std.mem.cutPrefix(u8, resource, bucket_arn)) |rest| {
            if (rest.len == 0 or rest[0] == '/') continue;
        }
        return scope.refuse(parameter, "\"{s}\" is not {s}, or that ARN with / and the key of its objects", .{ resource, bucket_arn });
    }
}
