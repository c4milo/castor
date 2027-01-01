//! Who may do what at AWS: `aws.iam_managed_policy`, `aws.iam_role` and `aws.iam_instance_profile`. castor has no users,
//! groups or access keys, because an access key works until somebody deletes it.
const std = @import("std");
const alondra = @import("alondra");
const Arn = @import("arn.zig").Arn;
const checks = @import("checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const policy_document = @import("policy_document.zig");
const scope_module = @import("../scope.zig");
const statement_module = @import("statement.zig");
const trust_policy = @import("trust_policy.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Statement = statement_module.Statement;
const Tags = scope_module.Tags;
const text_module = dique.text;

/// What AWS allows in the names of IAM, besides letters and digits.
const name_characters = checks.iam_name_characters;
/// AWS leaves it out of the characters of a description.
const no_break_space = 0xa0;

const path_rule: Rule = .{ .format = .{ .is_valid = is_path, .description = path_description } };
const path_description = std.fmt.comptimePrint("a path such as /teams/storage/, of {d} characters or fewer", .{limits.iam_path_characters_max});
const description_rule: Rule = .{ .text = .{ .characters_max = limits.iam_description_characters_max } };
const policy_arn_rule: Rule = .{ .format = .{ .is_valid = is_policy_arn, .description = "an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" } };

/// AWS::IAM::ManagedPolicy, a policy that several roles can share.
pub const IamManagedPolicy = struct {
    name: []const u8,
    account: Handle(location.Account),
    statements: []const Statement,
    /// Null leaves the path as AWS has it, which is `/`.
    path: ?[]const u8 = null,
    /// AWS cannot change it later.
    description: ?[]const u8 = null,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.iam_name_characters_max, .other_characters = name_characters } },
        .statements = Rule{ .non_empty = "the policy needs a statement" },
        .path = Rule{ .format = .{ .is_valid = is_policy_path, .description = path_description } },
        .description = description_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };

    pub fn check(policy: IamManagedPolicy, scope: Scope) Error!void {
        try check_statements(scope, "statements", null, policy.statements);
        try policy_document.check_characters(scope, "statements", policy_document.count(scope.resources, policy.statements).characters, limits.managed_policy_characters_max);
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
    /// Null leaves the path as AWS has it, which is `/`.
    path: ?[]const u8 = null,
    description: ?[]const u8 = null,
    /// The most seconds that a session of the role can last. Null leaves it as AWS has it, which is an hour.
    max_session_duration: ?u32 = null,
    /// The most that the role may do, whatever its other policies allow.
    permissions_boundary: ?Handle(IamManagedPolicy) = null,
    /// A boundary that no file declares. A role has only one of the two.
    permissions_boundary_arn: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.role_name_characters_max, .other_characters = name_characters } },
        .assume_role_policy = Rule{ .non_empty = "the role needs a statement that says who can assume it" },
        .managed_policy_arns = policy_arn_rule,
        .path = path_rule,
        .description = description_rule,
        .max_session_duration = Rule{ .range = limits.role_session_duration_seconds },
        .permissions_boundary_arn = policy_arn_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };

    pub fn check(role: IamRole, scope: Scope) Error!void {
        try check_role_tags(scope, role.tags);
        if (role.description) |text| if (!is_latin_1(text)) return scope.refuse("description", "\"{s}\" has a character that is not in Latin-1", .{text});
        try trust_policy.check(scope, role.account, role.assume_role_policy);
        var characters: usize = 0;
        for (role.policies.entries) |policy| {
            try dique.check_name(scope, "policies", policy.key, limits.iam_name_characters_max, name_characters);
            if (policy.value.len == 0) return scope.refuse("policies", "the policy {s} needs a statement", .{policy.key});
            try check_statements(scope, "policies", policy.key, policy.value);
            characters += policy_document.count(scope.resources, policy.value).characters;
        }
        try policy_document.check_characters(scope, "policies", characters, limits.role_policies_characters_max);
        try role.check_managed_policies(scope);
        try role.check_boundary(scope);
    }

    fn check_boundary(role: IamRole, scope: Scope) Error!void {
        if (role.permissions_boundary != null and role.permissions_boundary_arn != null) return scope.fail("the role takes only one of permissions_boundary and permissions_boundary_arn", .{});
        if (role.permissions_boundary) |handle| try checks.check_same_location(scope, role, "permissions_boundary", handle);
        if (role.permissions_boundary_arn) |arn| try role.check_policy_account(scope, "permissions_boundary_arn", arn);
    }

    /// Refuses a policy of another account, which the role cannot have.
    fn check_policy_account(role: IamRole, scope: Scope, parameter: ?[]const u8, arn: []const u8) Error!void {
        const account = account_of_policy(arn).?;
        const own_account = scope.resources.get(role.account).id;
        if (std.mem.eql(u8, account, "aws") or std.mem.eql(u8, account, own_account)) return;
        return scope.refuse(parameter, "{s} is not a policy of AWS or of the account {s}", .{ arn, own_account });
    }

    fn check_managed_policies(role: IamRole, scope: Scope) Error!void {
        const count = role.managed_policies.len + role.managed_policy_arns.len;
        if (count > limits.role_managed_policies_max) return scope.fail("{d} managed policies are more than {d}, the most for a role", .{ count, limits.role_managed_policies_max });
        for (role.managed_policies, 0..) |handle, index| {
            try checks.check_same_location(scope.at(.{ .list = "managed_policies", .index = index }), role, null, handle);
        }
        try scope.check_unique("managed_policies", role.managed_policies);
        try scope.check_unique("managed_policy_arns", role.managed_policy_arns);
        for (role.managed_policy_arns, 0..) |arn, index| {
            try role.check_policy_account(scope.at(.{ .list = "managed_policy_arns", .index = index }), null, arn);
        }
    }
};

/// AWS::IAM::InstanceProfile
pub const IamInstanceProfile = struct {
    name: []const u8,
    role: Handle(IamRole),
    /// Null leaves the path as AWS has it, which is `/`.
    path: ?[]const u8 = null,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.iam_name_characters_max, .other_characters = name_characters } },
        .path = path_rule,
    };

    pub const key: Key = .{ .fields = &.{"name"}, .ignores_case = true };
    pub const parent = "role";
};

/// For a role, `Team` and `team` are one key.
fn check_role_tags(scope: Scope, tags: Tags) Error!void {
    try checks.check_iam_tag_values(scope, tags);
    for (tags.entries, 0..) |tag, index| {
        for (tags.entries[0..index]) |earlier| {
            if (std.ascii.eqlIgnoreCase(tag.key, earlier.key)) return scope.refuse("tags", "{s} and {s} are one key for a role", .{ earlier.key, tag.key });
        }
    }
}

/// Checks the statements of a policy that says what its role may do. A failure names the parameter `list`, and `key` when
/// that is a dict.
fn check_statements(scope: Scope, list: []const u8, key: ?[]const u8, statements: []const Statement) Error!void {
    for (statements, 0..) |statement, index| {
        const element = scope.at(.{ .list = list, .key = key, .index = index });
        if (statement.principal_service != null) return element.fail("the statement takes no principal_service", .{});
        if (statement.principals.len > 0) return element.fail("the statement takes no principals", .{});
        try statement.check(element, statements[0..index]);
        try statement.check_resources(element);
    }
}

/// Whether the text is `/`, or starts and ends with `/` and has only printable characters between.
fn is_path(text: []const u8) bool {
    if (text.len == 0 or text.len > limits.iam_path_characters_max) return false;
    return text[0] == '/' and text[text.len - 1] == '/' and text_module.has_only(text, std.ascii.isGraphical, "");
}

/// For a managed policy, AWS takes fewer characters in a path, and no two slashes together.
fn is_policy_path(text: []const u8) bool {
    return is_path(text) and std.mem.find(u8, text, "//") == null and text_module.has_only(text, std.ascii.isAlphanumeric, name_characters ++ "/");
}

/// Whether each character is in the table Latin-1, the only ones that AWS takes in the description of a role.
fn is_latin_1(text: []const u8) bool {
    const view = std.unicode.Utf8View.init(text) catch return false;
    var characters = view.iterator();
    while (characters.nextCodepoint()) |character| {
        if (character == no_break_space or character > std.math.maxInt(u8)) return false;
    }
    return true;
}

fn is_policy_arn(text: []const u8) bool {
    return account_of_policy(text) != null;
}

/// The account of a policy, or null when the text is no ARN of a policy. It is `aws` for the policies of AWS.
fn account_of_policy(text: []const u8) ?[]const u8 {
    const arn = Arn.parse_exact(text) orelse return null;
    if (!std.mem.eql(u8, arn.service, "iam") or arn.region.len > 0) return null;
    const name = std.mem.cutPrefix(u8, arn.resource, "policy/") orelse return null;
    // A policy can have a path before its name, such as `service-role/`.
    const is_name = name.len > 0 and name[name.len - 1] != '/' and text_module.has_only(name, std.ascii.isAlphanumeric, name_characters ++ "/");
    return if (is_name) arn.account else null;
}

test "the paths of IAM" {
    const longest = "/" ++ "a" ** 510 ++ "/";
    for ([_][]const u8{ "/", "/teams/", "/teams/storage/", longest }) |text| try std.testing.expect(is_path(text) and is_policy_path(text));
    for ([_][]const u8{ "/a*/", "//", "/a\"/" }) |text| try std.testing.expect(is_path(text) and !is_policy_path(text));
    for ([_][]const u8{ "", "teams", "/teams", "teams/", "/a b/", "/\u{e9}/", "/a" ++ longest }) |text| try std.testing.expect(!is_path(text) and !is_policy_path(text));
}
