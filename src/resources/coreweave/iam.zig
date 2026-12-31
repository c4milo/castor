//! The access of people and programs to CoreWeave: `coreweave_iam_service_account`, `coreweave_iam_access_policy`,
//! `coreweave_workload_federation_oidc_config` and `coreweave_iam_service_account_oidc_trust_config`.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("../checks.zig");
const dique = @import("dique");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const rules_module = @import("rules.zig");
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

const organization_id_characters = 6;

const id_rule: Rule = .{ .format = .{ .is_valid = is_id, .description = std.fmt.comptimePrint("an ID: 1 to {d} lowercase letters, digits and hyphens, with a letter at the start and no hyphen at the end", .{limits.coreweave_id_characters_max}) } };
const organization_rule: Rule = .{ .format = .{ .is_valid = is_organization_id, .description = std.fmt.comptimePrint("the ID of an organization: {d} lowercase letters and digits", .{organization_id_characters}) } };
const user_rule: Rule = .{ .format = .{ .is_valid = is_user, .description = "the name of a user such as organizations/a1b2c3/users/<user>" } };
const group_rule: Rule = .{ .format = .{ .is_valid = is_group, .description = "the name of a group such as organizations/a1b2c3/groups/<group>" } };

/// An identity for a program.
pub const IamServiceAccount = struct {
    id: []const u8,
    organization_id: []const u8,
    /// Whether the account can sign in. Without a value, castor leaves it as it is.
    active: ?bool = null,
    display_name: ?[]const u8 = null,

    pub const rules = .{
        .id = id_rule,
        .organization_id = organization_rule,
        .display_name = Rule{ .text = .{ .characters_max = limits.service_account_display_name_characters_max } },
    };

    pub const key: Key = .{ .fields = &.{ "id", "organization_id" } };
    pub const name_field = "id";
};

/// Gives actions to people and programs.
pub const IamAccessPolicyRule = struct {
    /// Such as `read_auth`.
    actions: []const []const u8,
    /// Such as `organizations/a1b2c3/users/<user>`.
    users: []const []const u8 = &.{},
    /// Such as `organizations/a1b2c3/groups/<group>`.
    groups: []const []const u8 = &.{},
    service_accounts: []const Handle(IamServiceAccount) = &.{},

    pub const rules = .{ .actions = rules_module.not_empty, .users = user_rule, .groups = group_rule };

    fn check(rule: IamAccessPolicyRule, scope: Scope, organization_id: []const u8) Error!void {
        if (rule.actions.len == 0) return scope.refuse("actions", "the rule needs an action", .{});
        try checks.check_count(scope, "actions", rule.actions.len, limits.access_policy_rule_actions_max, "actions");
        try checks.check_count(scope, "users", rule.users.len, limits.access_policy_rule_users_max, "users");
        try checks.check_count(scope, "groups", rule.groups.len, limits.access_policy_rule_groups_max, "groups");
        try checks.check_count(scope, "service_accounts", rule.service_accounts.len, limits.access_policy_rule_service_accounts_max, "service accounts");
        try checks.refuse_repeated(scope, "actions", rule.actions);
        try checks.refuse_repeated(scope, "users", rule.users);
        try checks.refuse_repeated(scope, "groups", rule.groups);
        try scope.check_unique("service_accounts", rule.service_accounts);
        for (rule.service_accounts) |handle| {
            const account = scope.resources.get(handle);
            if (!std.mem.eql(u8, account.organization_id, organization_id)) return scope.refuse("service_accounts", "{s} is in the organization {s}, and not in {s}", .{ account.id, account.organization_id, organization_id });
        }
    }
};

pub const IamAccessPolicy = struct {
    access_policy_id: []const u8,
    organization_id: []const u8,
    description: []const u8 = "",
    rules: []const IamAccessPolicyRule = &.{},

    pub const field_rules = .{
        .access_policy_id = id_rule,
        .organization_id = organization_rule,
        .description = Rule.custom,
    };

    pub const key: Key = .{ .fields = &.{ "access_policy_id", "organization_id" } };
    pub const name_field = "access_policy_id";

    pub fn check(policy: IamAccessPolicy, scope: Scope) Error!void {
        if (text_module.count_characters(policy.description) == null) return scope.refuse("description", "the text has a control character, or is not UTF-8", .{});
        try checks.check_count(scope, "rules", policy.rules.len, limits.access_policy_rules_max, "rules");
        for (policy.rules, 0..) |rule, index| try rule.check(scope.at(.{ .list = "rules", .index = index }), policy.organization_id);
    }
};

/// An issuer of tokens outside CoreWeave, such as GitHub Actions, that the organization trusts.
pub const WorkloadFederationOidcConfig = struct {
    name: []const u8,
    issuer_url: []const u8,
    /// The claim `aud` of the tokens.
    audience: []const u8,
    /// Whether CoreWeave accepts the tokens. Without a value, castor leaves it as it is.
    active: ?bool = null,
    description: ?[]const u8 = null,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.oidc_config_name_characters_max, .other_characters = "-_" } },
        .issuer_url = Rule{ .format = .{ .is_valid = is_issuer_url, .description = std.fmt.comptimePrint("a URL such as https://token.actions.githubusercontent.com, with {d} characters or fewer. Only an issuer on this computer can have http://", .{limits.oidc_config_characters_max}) } },
        .audience = Rule{ .text = .{ .characters_max = limits.oidc_config_characters_max } },
        .description = Rule{ .text = .{ .characters_max = limits.oidc_config_characters_max } },
    };

    /// CoreWeave does not document whether two configurations can have the same name. castor needs a difference to tell them
    /// apart.
    pub const key: Key = .{ .fields = &.{"name"} };
};

/// Lets the holder of a token of an outside issuer act as a service account.
pub const IamServiceAccountOidcTrustConfig = struct {
    id: []const u8,
    service_account: Handle(IamServiceAccount),
    workload_federation_oidc_config: Handle(WorkloadFederationOidcConfig),
    /// The expression in CEL that is true for the tokens that CoreWeave accepts.
    cel: []const u8,
    description: ?[]const u8 = null,

    pub const rules = .{
        .id = id_rule,
        .cel = rules_module.not_blank(limits.trust_config_expression_characters_max),
        .description = Rule{ .text = .{ .characters_max = limits.trust_config_description_characters_max } },
    };

    pub const key: Key = .{ .fields = &.{ "id", "service_account" } };
    pub const parent = "service_account";
    pub const name_field = "id";
};

fn is_id(text: []const u8) bool {
    return text.len <= limits.coreweave_id_characters_max and rules_module.is_lowercase_label(text) and std.ascii.isLower(text[0]);
}

fn is_organization_id(text: []const u8) bool {
    return text.len == organization_id_characters and text_module.has_only(text, text_module.is_lower_or_digit, "");
}

fn is_user(text: []const u8) bool {
    return is_member(text, "/users/");
}

fn is_group(text: []const u8) bool {
    return is_member(text, "/groups/");
}

/// Whether the text has the form `organizations/<organization><collection><member>`.
fn is_member(text: []const u8, collection: []const u8) bool {
    const rest = std.mem.cutPrefix(u8, text, "organizations/") orelse return false;
    if (rest.len < organization_id_characters or !is_organization_id(rest[0..organization_id_characters])) return false;
    const member = std.mem.cutPrefix(u8, rest[organization_id_characters..], collection) orelse return false;
    return rules_module.is_not_empty(member) and std.mem.findScalar(u8, member, '/') == null;
}

/// Whether the text is a URL with HTTPS, or one with HTTP for the computer itself.
fn is_issuer_url(text: []const u8) bool {
    if (!rules_module.is_url(text) or text_module.count_characters(text).? > limits.oidc_config_characters_max) return false;
    const rest = std.mem.cutPrefix(u8, text, "http://") orelse return true;
    const authority = rest[0 .. std.mem.findAny(u8, rest, "/?#") orelse rest.len];
    // A user name before the host could look like the host.
    if (std.mem.findScalar(u8, authority, '@') != null) return false;
    if (std.mem.eql(u8, authority, "[::1]") or std.mem.startsWith(u8, authority, "[::1]:")) return true;
    const host, _ = std.mem.cutScalar(u8, authority, ':') orelse .{ authority, "" };
    return std.mem.eql(u8, host, "localhost") or std.mem.endsWith(u8, host, ".localhost") or is_loopback_address(host);
}

fn is_loopback_address(host: []const u8) bool {
    const address = ipv4_block.parse_address(host) orelse return false;
    return address >> 24 == 127;
}

test "the IDs, the members and the issuers" {
    for ([_][]const u8{ "a", "ci-deployer-1", "a" ** 63 }) |text| try std.testing.expect(is_id(text));
    for ([_][]const u8{ "", "1a", "-a", "a-", "A", "a_b", "a" ** 64 }) |text| try std.testing.expect(!is_id(text));
    for ([_][]const u8{ "a1b2c3", "000000" }) |text| try std.testing.expect(is_organization_id(text));
    for ([_][]const u8{ "", "a1b2c", "a1b2c34", "A1b2c3", "a1-2c3" }) |text| try std.testing.expect(!is_organization_id(text));
    try std.testing.expect(is_user("organizations/a1b2c3/users/u@example.com") and is_group("organizations/a1b2c3/groups/g"));
    for ([_][]const u8{ "", "u", "organizations/a1/users/u", "organizations/a1b2c3/users/", "organizations/a1b2c3/users/a/b", "organizations/a1b2c3/groups/g", "organizations/a1b2c3" }) |text| try std.testing.expect(!is_user(text));
    for ([_][]const u8{ "https://login.example.com", "http://localhost", "http://localhost:8080/a", "http://idp.localhost/", "http://127.0.0.1:80", "http://127.1.2.3", "http://[::1]:80/a", "http://[::1]" }) |text| try std.testing.expect(is_issuer_url(text));
    for ([_][]const u8{ "", "login.example.com", "http://login.example.com", "http://localhost.example.com", "http://127.0.0.1.example.com", "http://128.0.0.1", "http://[::2]", "http://[::1].example.com", "http://user@localhost.example.com:80", "http://localhost:80@example.com", "http://localhost@example.com", "https://" ++ "a" ** 1017 }) |text| try std.testing.expect(!is_issuer_url(text));
}
