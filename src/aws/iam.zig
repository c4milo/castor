//! Who may do what at AWS: `aws_iam_managed_policy`, `aws_iam_role` and `aws_iam_instance_profile`, and
//! `Statement`, a rule of a policy.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../limits.zig");
const location = @import("location.zig");
const scope_module = @import("scope.zig");
const text_module = @import("text.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;

/// What AWS allows in the names of IAM, besides letters and digits.
const name_characters = "_+=,.@-";

pub const Effect = enum { Allow, Deny };

/// One rule of an IAM policy.
pub const Statement = struct {
    effect: Effect = .Allow,
    /// Such as `s3:GetObject`.
    actions: []const []const u8,
    /// The ARNs that the actions apply to. A rule in `assume_role_policy` has none, because it applies to its role.
    resources: []const []const u8 = &.{},
    /// The AWS service that can assume the role, such as `ec2.amazonaws.com`. Only a rule in `assume_role_policy` has it.
    principal_service: ?[]const u8 = null,
};

/// AWS::IAM::ManagedPolicy, a policy that several roles can share.
pub const IamManagedPolicy = struct {
    name: []const u8,
    account: Handle(location.Account),
    statements: []const Statement,

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };

    pub fn check(policy: IamManagedPolicy, scope: Scope) Error!void {
        try scope.check_name("name", policy.name, limits.iam_name_characters_max, name_characters);
        if (policy.statements.len == 0) return scope.refuse("statements", "the policy needs a statement", .{});
        try check_statements(scope, "statements", null, policy.statements);
    }
};

/// AWS::IAM::Role
pub const IamRole = struct {
    name: []const u8,
    account: Handle(location.Account),
    /// Who can assume the role.
    assume_role_policy: []const Statement,
    /// What the role may do.
    policies: alondra.Dict([]const u8, []const Statement) = .{ .entries = &.{} },
    managed_policies: []const Handle(IamManagedPolicy) = &.{},
    /// Policies that no file declares, such as those of AWS: `arn:aws:iam::aws:policy/ReadOnlyAccess`.
    managed_policy_arns: []const []const u8 = &.{},
    tags: Tags = scope_module.no_tags,

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };

    pub fn check(role: IamRole, scope: Scope) Error!void {
        try scope.check_name("name", role.name, limits.role_name_characters_max, name_characters);
        try check_role_tags(scope, role.tags);
        try role.check_trust(scope);
        for (role.policies.entries) |policy| {
            try scope.check_name("policies", policy.key, limits.iam_name_characters_max, name_characters);
            if (policy.value.len == 0) return scope.refuse("policies", "the policy {s} needs a statement", .{policy.key});
            try check_statements(scope, "policies", policy.key, policy.value);
        }
        for (role.managed_policies, 0..) |handle, index| {
            try scope.at(.{ .list = "managed_policies", .index = index }).check_same_location(role, null, handle);
        }
        try scope.check_unique("managed_policies", role.managed_policies);
        try scope.check_unique("managed_policy_arns", role.managed_policy_arns);
        for (role.managed_policy_arns, 0..) |arn, index| {
            const element = scope.at(.{ .list = "managed_policy_arns", .index = index });
            const account = account_of_policy(arn) orelse return element.fail("\"{s}\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess", .{arn});
            const own_account = scope.resources.get(role.account).id;
            if (std.mem.eql(u8, account, "aws") or std.mem.eql(u8, account, own_account)) continue;
            return element.fail("{s} is not a policy of AWS or of the account {s}", .{ arn, own_account });
        }
    }

    fn check_trust(role: IamRole, scope: Scope) Error!void {
        if (role.assume_role_policy.len == 0) return scope.refuse("assume_role_policy", "the role needs a statement that says who can assume it", .{});
        for (role.assume_role_policy, 0..) |statement, index| {
            const element = scope.at(.{ .list = "assume_role_policy", .index = index });
            try check_trust_actions(element, statement);
            const service = statement.principal_service orelse return element.fail("the statement needs principal_service", .{});
            if (!is_service(service)) return element.refuse("principal_service", "\"{s}\" is not a service such as ec2.amazonaws.com", .{service});
            if (statement.resources.len > 0) return element.fail("the statement takes no resources", .{});
        }
    }
};

/// AWS::IAM::InstanceProfile
pub const IamInstanceProfile = struct {
    name: []const u8,
    role: Handle(IamRole),

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };
    pub const parent = "role";

    pub fn check(profile: IamInstanceProfile, scope: Scope) Error!void {
        try scope.check_name("name", profile.name, limits.iam_name_characters_max, name_characters);
    }
};

/// For a role, `Team` and `team` are one key. IAM keeps `aws:` for itself in the values too.
fn check_role_tags(scope: Scope, tags: Tags) Error!void {
    for (tags.entries, 0..) |tag, index| {
        if (std.ascii.startsWithIgnoreCase(tag.value, "aws:")) return scope.refuse("tags", "the value of {s} starts with aws:, which AWS keeps for itself", .{tag.key});
        for (tags.entries[0..index]) |earlier| {
            if (std.ascii.eqlIgnoreCase(tag.key, earlier.key)) return scope.refuse("tags", "{s} and {s} are one key for a role", .{ earlier.key, tag.key });
        }
    }
}

/// Checks the statements of a policy. A failure names the parameter `list`, and `key` when that is a dict.
fn check_statements(scope: Scope, list: []const u8, key: ?[]const u8, statements: []const Statement) Error!void {
    for (statements, 0..) |statement, index| {
        const element = scope.at(.{ .list = list, .key = key, .index = index });
        try check_actions(element, statement);
        if (statement.principal_service != null) return element.fail("the statement takes no principal_service", .{});
        if (statement.resources.len == 0) return element.fail("the statement needs resources", .{});
        for (statement.resources) |resource| {
            if (std.mem.eql(u8, resource, "*") or is_arn(resource)) continue;
            return element.refuse("resources", "\"{s}\" is not \"*\" or a complete ARN such as arn:aws:s3:::files/*", .{resource});
        }
    }
}

/// Whether the text has the form `<service>.amazonaws.com`. China has `amazonaws.com.cn`.
fn is_service(text: []const u8) bool {
    const name = std.mem.cutSuffix(u8, text, ".amazonaws.com") orelse std.mem.cutSuffix(u8, text, ".amazonaws.com.cn") orelse return false;
    return name.len > 0 and text_module.has_only(name, text_module.is_lower_or_digit, ".-");
}

/// The account of a policy, or null when the text is no ARN of a policy. It is `aws` for the policies of AWS. China and
/// GovCloud have other partitions than `aws`.
fn account_of_policy(arn: []const u8) ?[]const u8 {
    const partition, const rest = std.mem.cut(u8, arn, ":iam::") orelse return null;
    const account, const name = std.mem.cut(u8, rest, ":policy/") orelse return null;
    const is_partition = for ([_][]const u8{ "arn:aws", "arn:aws-cn", "arn:aws-us-gov" }) |known| {
        if (std.mem.eql(u8, partition, known)) break true;
    } else false;
    // A policy can have a path before its name, such as `service-role/`.
    const is_name = name.len > 0 and name[name.len - 1] != '/' and text_module.has_only(name, std.ascii.isAlphanumeric, name_characters ++ "/");
    return if (is_partition and is_name) account else null;
}

/// Whether the text has the six fields of an ARN, `arn:<partition>:<service>:<region>:<account>:<resource>`. The region
/// and the account can be empty. AWS completes a shorter ARN with `*`, which can allow more than a person expects, so
/// castor refuses it. AWS allows no wildcard in the partition and in the service.
fn is_arn(text: []const u8) bool {
    var fields = std.mem.splitScalar(u8, text, ':');
    if (!std.mem.eql(u8, fields.first(), "arn")) return false;
    for ([_]bool{ true, true, false, false }) |is_needed| {
        const field = fields.next() orelse return false;
        if (is_needed and (field.len == 0 or std.mem.findAny(u8, field, "*?") != null)) return false;
    }
    return fields.rest().len > 0;
}

/// Whether the text has the form `<service>:<action>`. The action can have `*` and `?` for other characters.
fn is_action(text: []const u8) bool {
    const service, const action = std.mem.cut(u8, text, ":") orelse return false;
    if (service.len == 0 or action.len == 0) return false;
    return text_module.has_only(service, std.ascii.isAlphanumeric, "-") and text_module.has_only(action, std.ascii.isAlphanumeric, "*?");
}

/// AWS takes only the actions of its Security Token Service in `assume_role_policy`.
fn check_trust_actions(scope: Scope, statement: Statement) Error!void {
    try check_actions(scope, statement);
    for (statement.actions) |action| {
        if (!std.mem.startsWith(u8, action, "sts:")) return scope.refuse("actions", "\"{s}\" does not start with sts:, as in sts:AssumeRole", .{action});
    }
}

fn check_actions(scope: Scope, statement: Statement) Error!void {
    if (statement.actions.len == 0) return scope.fail("the statement needs actions", .{});
    for (statement.actions) |action| {
        if (std.mem.eql(u8, action, "*") or is_action(action)) continue;
        return scope.refuse("actions", "\"{s}\" is not an action such as s3:GetObject", .{action});
    }
}
