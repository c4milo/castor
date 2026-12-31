//! The checks of `assume_role_policy`, which says who can assume a role.
//!
//! An OIDC provider such as GitHub signs tokens for each of its customers. A trust policy that names only the provider lets
//! all of them assume the role. AWS refuses such a policy when it has no condition on the customer. castor also
//! refuses a condition that a token of another customer can match.
const std = @import("std");
const alondra = @import("alondra");
const Arn = @import("arn.zig").Arn;
const condition = @import("condition.zig");
const limits = @import("../limits.zig");
const location = @import("location.zig");
const Mistake = @import("../mistake.zig").Mistake;
const policy_document = @import("policy_document.zig");
const scope_module = @import("scope.zig");
const statement_module = @import("statement.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Principal = statement_module.Principal;
const Scope = scope_module.Scope;
const Statement = statement_module.Statement;

const parameter = "assume_role_policy";
const remove_resources = "Remove the argument. A trust policy is always for the role that has it";

/// The actions that give the credentials of a role. Each kind of principal can use only one.
const assume_role = "sts:AssumeRole";
const assume_role_with_web_identity = "sts:AssumeRoleWithWebIdentity";
const assume_role_with_saml = "sts:AssumeRoleWithSAML";

/// A value that a token of another customer can match, and the comparison of its condition.
const OpenValue = struct { text: []const u8, key: []const u8, comparison: condition.Operator.Comparison };

/// An OIDC provider with many customers, and the key that tells them apart.
const SharedProvider = struct {
    issuer: []const u8,
    key: []const u8,
    /// A condition on this key is enough too.
    other_key: ?[]const u8 = null,
    /// The claims that name a customer at the start of the value. Empty when castor does not know the form of the value.
    /// Such a value takes no wildcard.
    customer_claims: []const []const u8 = &.{},
    /// Who could assume the role.
    customer: []const u8 = "customer of the provider",
    hint: []const u8 = "Use a complete value, without a wildcard or a variable",

    /// Every condition must hold, so one that limits the key is enough.
    fn check_limit(provider: SharedProvider, scope: Scope, conditions: condition.Conditions) Error!void {
        var open: ?OpenValue = null;
        for (conditions.entries) |entry| {
            const operator = condition.Operator.parse(entry.key).?;
            if (!needs_value(operator)) continue;
            for (entry.value.entries) |known| {
                if (!provider.has_key(known.key)) continue;
                open = .{ .text = provider.find_open(known.value) orelse return, .key = known.key, .comparison = operator.comparison };
            }
        }
        provider.explain(scope.mistake, open);
        const value = open orelse return scope.fail("without a StringEquals or StringLike condition on {s}, any {s} could assume the role. An operator with IfExists or ForAllValues does not count", .{ provider.key, provider.customer });
        return scope.refuse("conditions", "with the value \"{s}\" of {s}, any {s} could assume the role. {s}", .{ value.text, value.key, provider.customer, provider.hint });
    }

    /// `open` is the value that is open, or null when no condition limits the key.
    fn explain(provider: SharedProvider, mistake: *Mistake, open: ?OpenValue) void {
        mistake.headline.print("Any {s} could assume the role", .{provider.customer});
        const value = open orelse {
            mistake.note.print("no StringEquals or StringLike condition on {s}", .{provider.key});
            return mistake.help.print("Add this condition. An operator with IfExists or ForAllValues does not count", .{});
        };
        mistake.value = value.text;
        // The hint of a provider with these claims has a wildcard in it.
        const needs_like = value.comparison != .StringLike and provider.customer_claims.len > 0;
        mistake.help.print("{s}{s}", .{ if (needs_like) "Use StringLike. " else "", provider.hint });
        if (value.text.len == 0) {
            mistake.headline.print("The value of {s} is empty", .{value.key});
            return mistake.note.print("no token has an empty value", .{});
        }
        if (value.comparison != .StringLike and std.mem.findAny(u8, value.text, "*?") != null) {
            mistake.headline.print("{t} takes no wildcard", .{value.comparison});
            return mistake.note.print("no token has exactly the value \"{s}\"", .{value.text});
        }
        if (provider.has_wildcard_in_name(value.text)) return mistake.note.print("\"{s}\" has a wildcard before the end of the name", .{value.text});
        mistake.note.print("\"{s}\" does not say which customer", .{value.text});
    }

    fn has_key(provider: SharedProvider, key: []const u8) bool {
        if (std.ascii.eqlIgnoreCase(provider.key, key)) return true;
        return std.ascii.eqlIgnoreCase(provider.other_key orelse return false, key);
    }

    /// The first value that is open. The condition holds when one value matches, so one is enough to let others in.
    fn find_open(provider: SharedProvider, values: []const []const u8) ?[]const u8 {
        for (values) |value| {
            if (provider.is_open(value)) return value;
        }
        return null;
    }

    /// Whether a token of another customer can have this value. The name of the customer must be complete before the first
    /// wildcard, because `repo:octo*` also stands for `octopus`. A variable can stand for any text, as a wildcard does. A
    /// customer of GitHub or GitLab chooses the claims in its `sub`, so a value that starts with another claim is open too.
    fn is_open(provider: SharedProvider, value: []const u8) bool {
        const wildcard = std.mem.findAny(u8, value, "*?") orelse value.len;
        const end = @min(wildcard, std.mem.find(u8, value, "${") orelse value.len);
        const is_exact = end == value.len and value.len > 0;
        if (provider.customer_claims.len == 0) return !is_exact;
        const claim, const rest = std.mem.cutScalar(u8, value[0..end], ':') orelse return !is_exact;
        if (!provider.has_customer_claim(claim)) return true;
        const name_length = std.mem.findAny(u8, rest, "/@:") orelse if (is_exact) rest.len else 0;
        return name_length == 0;
    }

    fn has_customer_claim(provider: SharedProvider, claim: []const u8) bool {
        for (provider.customer_claims) |known| {
            if (std.mem.eql(u8, known, claim)) return true;
        }
        return false;
    }

    /// Whether an open value names the claim of the customer, and has a wildcard in the name after it, as in `repo:octo*`.
    fn has_wildcard_in_name(provider: SharedProvider, value: []const u8) bool {
        const claim, const rest = std.mem.cutScalar(u8, value, ':') orelse return false;
        if (!provider.has_customer_claim(claim)) return false;
        const end = std.mem.findAny(u8, rest, "/@:*?$") orelse return false;
        return rest[end] == '*' or rest[end] == '?';
    }
};

/// A role that trusts one of these needs a condition on the key. The first three are open to everybody with an account
/// there. AWS refuses a trust policy for the others without the condition: they are the list of "Identity-provider controls
/// for shared OIDC providers" in the IAM User Guide, read on 2026-12-30. For GitHub, AWS also takes the claim
/// `job_workflow_ref`. castor does not: any repository can call a public workflow.
const shared_providers = [_]SharedProvider{
    .{ .issuer = "accounts.google.com", .key = "accounts.google.com:aud", .other_key = "accounts.google.com:sub", .customer = "user of the provider" },
    .{ .issuer = "graph.facebook.com", .key = "graph.facebook.com:app_id", .other_key = "graph.facebook.com:id", .customer = "user of the provider" },
    .{ .issuer = "www.amazon.com", .key = "www.amazon.com:app_id", .other_key = "www.amazon.com:user_id", .customer = "user of the provider" },
    .{
        .issuer = "token.actions.githubusercontent.com",
        .key = "token.actions.githubusercontent.com:sub",
        .customer_claims = &.{ "repo", "repository", "repository_id", "repository_owner", "repository_owner_id" },
        .customer = "repository on GitHub",
        .hint = "Start with the complete name of the owner, as in repo:octo-org/octo-repo:*",
    },
    .{ .issuer = "gitlab.com", .key = "gitlab.com:sub", .customer_claims = &.{ "project_path", "project_id" }, .hint = "Start with the complete name of the group, as in project_path:group/project:*" },
    with_customer("app.terraform.io", "organization"),
    with_customer("agent.buildkite.com", "organization"),
    with_customer("oidc.codefresh.io", "account"),
    with_customer("scalr.io", "account"),
    with_claim("cognito-identity.amazonaws.com", "aud"),
    .{ .issuer = "sts.windows.net/33e01921-4d64-4f8c-a055-5bdaffd5e33d", .key = "sts:RoleSessionName" },
    with_claim("studio.datachain.ai/api", "sub"),
    with_claim("oidc-configuration.audit-log.githubusercontent.com", "sub"),
    with_claim("vstoken.actions.githubusercontent.com", "sub"),
    with_claim("rh-oidc.s3.us-east-1.amazonaws.com/22ejnvnnturfmt6km08idd0nt4hekbn7", "sub"),
    with_claim("rh-oidc.s3.us-east-1.amazonaws.com/23e3sd27sju1hoou6ohfs68vbno607tr", "sub"),
    with_claim("rh-oidc.s3.us-east-1.amazonaws.com/23ne21h005qjl3n33d8dui5dlrmv2tmg", "sub"),
    with_claim("rh-oidc.s3.us-east-1.amazonaws.com/24jrf12m5dj7ljlfb4ta2frhrcoadm26", "sub"),
    with_claim("oidc.op1.openshiftapps.com/2f785sojlpb85i7402pk3qogugim5nfb", "sub"),
    with_claim("oidc.op1.openshiftapps.com/2c51blsaqa9gkjt0o9rt11mle8mmropu", "sub"),
    with_claim("api.pulumi.com/oidc", "aud"),
    with_claim("sandboxes.cloud", "aud"),
    with_claim("tokens.cloud.shisho.dev", "sub"),
    with_claim("proidc.upbound.io", "sub"),
    with_claim("oidc.vercel.com", "aud"),
};

/// A provider whose `sub` starts with this claim and the name of the customer.
fn with_customer(comptime issuer: []const u8, comptime claim: []const u8) SharedProvider {
    return .{ .issuer = issuer, .key = issuer ++ ":sub", .customer_claims = &.{claim}, .hint = "Start with the complete name of the customer, as in " ++ claim ++ ":example:*" };
}

fn with_claim(comptime issuer: []const u8, comptime claim: []const u8) SharedProvider {
    return .{ .issuer = issuer, .key = issuer ++ ":" ++ claim };
}

/// Checks the trust policy of a role in `account`.
pub fn check(scope: Scope, account: Handle(location.Account), statements: []const Statement) Error!void {
    for (statements, 0..) |statement, index| {
        const element = scope.at(.{ .list = parameter, .index = index });
        try check_form(element, statement, statements[0..index]);
        for (statement.principals, 0..) |principal, principal_index| {
            const inner = element.at(.{ .list = "principals", .index = principal_index });
            try check_provider_account(inner, account, principal);
            if (statement.effect == .Allow) try check_action_of(inner, statement, principal);
        }
        if (statement.effect == .Allow) try check_customers(element, statement);
    }
    try policy_document.check_characters(scope, parameter, policy_document.count(scope.resources, statements).characters, limits.assume_role_policy_characters_max);
}

fn check_form(scope: Scope, statement: Statement, earlier: []const Statement) Error!void {
    try statement.check(scope, earlier);
    if (statement.not_actions.len > 0) return scope.fail_with_help("Use actions, as in sts:AssumeRole", "the statement takes no not_actions, because it needs an action of sts:", .{});
    for (statement.actions) |action| {
        if (!std.ascii.startsWithIgnoreCase(action, "sts:")) return scope.refuse("actions", "\"{s}\" does not start with sts:, as in sts:AssumeRole", .{action});
    }
    if (!statement.has_principal()) return scope.fail_with_help(example_of_principal(statement), "the statement needs principals or principal_service", .{});
    if (statement.resources.len > 0) return scope.fail_with_help(remove_resources, "the statement takes no resources", .{});
    if (statement.not_resources.len > 0) return scope.fail_with_help(remove_resources, "the statement takes no not_resources", .{});
    if (!statement.lets_everybody_in()) return;
    for ([_][]const u8{ assume_role_with_web_identity, assume_role_with_saml }) |action| {
        if (allows(statement, action)) return scope.fail_with_help("Name the provider with oidc_provider, saml_provider or federated", "the principal \"*\" does not say which provider can use {s}", .{action});
    }
}

/// The help for a statement that does not say who can assume the role.
fn example_of_principal(statement: Statement) []const u8 {
    if (!allows(statement, assume_role)) {
        if (allows(statement, assume_role_with_web_identity)) return "Say who the statement is for, as in principals = [Principal(oidc_provider = github)]";
        if (allows(statement, assume_role_with_saml)) return "Say who the statement is for, as in principals = [Principal(saml_provider = okta)]";
    }
    return "Say who the statement is for, as in principal_service = \"ec2.amazonaws.com\"";
}

/// AWS looks for the provider in the account of the role.
fn check_provider_account(scope: Scope, account: Handle(location.Account), principal: Principal) Error!void {
    const declared = scope.resources.get(account);
    const id = if (principal.oidc_provider) |handle|
        scope.resources.get(scope.resources.get(handle).account).id
    else if (principal.saml_provider) |handle|
        scope.resources.get(scope.resources.get(handle).account).id
    else
        // A provider that AWS knows itself, such as accounts.google.com, has no ARN.
        (Arn.parse(principal.federated orelse return) orelse return).account;
    if (!std.mem.eql(u8, id, declared.id)) return scope.fail_with_help("Use a provider in the account of the role", "the provider is in the account {s}, and the role in {s}", .{ id, declared.id });
}

/// Refuses a statement whose only action to assume the role is one that the principal cannot use.
fn check_action_of(scope: Scope, statement: Statement, principal: Principal) Error!void {
    if (principal.kind() != .Federated) return;
    const wanted = if (principal.issuer(scope.resources) == null) assume_role_with_saml else assume_role_with_web_identity;
    if (allows(statement, wanted)) return;
    for ([_][]const u8{ assume_role, assume_role_with_saml, assume_role_with_web_identity }) |other| {
        if (allows(statement, other)) {
            scope.mistake.help.print("Use {s} in actions", .{wanted});
            return scope.fail("the provider needs the action {s}, and cannot use {s}", .{ wanted, other });
        }
    }
}

/// Whether the statement names the action, also with wildcards. AWS ignores the case of an action.
fn allows(statement: Statement, action: []const u8) bool {
    for (statement.actions) |pattern| {
        if (matches(pattern, action)) return true;
    }
    return false;
}

/// Whether the pattern stands for the text: `*` for any characters, and `?` for one.
fn matches(pattern: []const u8, text: []const u8) bool {
    var in_pattern: usize = 0;
    var in_text: usize = 0;
    // The last `*`, and where the text after its characters starts.
    var star: ?usize = null;
    var after_star: usize = 0;
    while (in_text < text.len) {
        if (in_pattern < pattern.len and pattern[in_pattern] == '*') {
            star = in_pattern;
            after_star = in_text;
            in_pattern += 1;
        } else if (in_pattern < pattern.len and is_same_character(pattern[in_pattern], text[in_text])) {
            in_pattern += 1;
            in_text += 1;
        } else {
            // The `*` takes one character more.
            in_pattern = (star orelse return false) + 1;
            after_star += 1;
            in_text = after_star;
        }
    }
    return std.mem.trimEnd(u8, pattern[in_pattern..], "*").len == 0;
}

fn is_same_character(pattern: u8, character: u8) bool {
    return pattern == '?' or std.ascii.toLower(pattern) == std.ascii.toLower(character);
}

/// Refuses a statement that lets every customer of a shared OIDC provider assume the role.
fn check_customers(scope: Scope, statement: Statement) Error!void {
    if (!allows(statement, assume_role_with_web_identity)) return;
    for (statement.principals) |principal| {
        const issuer = principal.issuer(scope.resources) orelse continue;
        if (find_shared(issuer)) |provider| try provider.check_limit(scope, statement.conditions);
    }
}

/// Ignores a slash at the end of the issuer. The documents of AWS do not say whether AWS does.
fn find_shared(issuer: []const u8) ?SharedProvider {
    for (shared_providers) |provider| {
        if (std.ascii.eqlIgnoreCase(provider.issuer, std.mem.trimEnd(u8, issuer, "/"))) return provider;
    }
    return null;
}

/// Whether the condition holds only when the token has one of the values. With `IfExists` and `ForAllValues`, it also holds
/// for a token without the claim.
fn needs_value(operator: condition.Operator) bool {
    if (operator.if_exists or operator.set == .ForAllValues) return false;
    return switch (operator.comparison) {
        .StringEquals, .StringEqualsIgnoreCase, .StringLike => true,
        else => false,
    };
}

test "the pattern of an action" {
    for ([_][]const u8{ "sts:AssumeRole", "STS:assumerole", "sts:*", "sts:Assume*", "sts:*Role", "sts:A*e*e", "sts:AssumeRol?", "*", "sts:AssumeRole*" }) |pattern| try std.testing.expect(matches(pattern, assume_role));
    for ([_][]const u8{ "", "sts:TagSession", "sts:AssumeRole?", "sts:AssumeRoleWithSAML", "sts:*Session", "sts:Assume", "s3:*" }) |pattern| try std.testing.expect(!matches(pattern, assume_role));
}

test "a wildcard in the name of a customer" {
    const github = find_shared("token.actions.githubusercontent.com").?;
    for ([_][]const u8{ "repo:*", "repo:octo*", "repo:octo-?rg/a", "repo:*/octo-repo:*" }) |value| try std.testing.expect(github.has_wildcard_in_name(value));
    for ([_][]const u8{ "", "*", "repo:", "repo:/*", "environment:*", "repo:${aws:username}*", "repo:octo-org/*" }) |value| try std.testing.expect(!github.has_wildcard_in_name(value));
}

test "the values that name a customer" {
    const Case = struct { []const u8, []const []const u8, []const []const u8 };
    for ([_]Case{
        .{
            "token.actions.githubusercontent.com",
            &.{ "repo:octo-org/octo-repo:ref:refs/heads/main", "repo:octo-org@123456/octo-repo@456789:*", "repo:octo-org/*", "repo:octo-org@123456/*", "repository_owner:octo-org:*", "repository_owner:octo-org" },
            &.{ "", "*", "?*", "repo:", "repo:*", "repo:octo*", "repo:octo-org*", "repo:*/octo-repo:*", "repo:/*", "r*", "*:ref:refs/heads/main", "environment:production", "environment:production:*", "job_workflow_ref:octo-org/deploy/*", "repo:${aws:username}/a", "${token.actions.githubusercontent.com:sub}" },
        },
        .{ "gitlab.com", &.{ "project_path:group/project:*", "project_id:22:ref_type:branch:ref:main" }, &.{ "project_path:*", "project_path:group*", "*:ref_type:branch:ref:main", "ref_type:branch:ref:main" } },
        // The second value is the ID of a pipeline, which Buildkite can write alone.
        .{ "agent.buildkite.com", &.{ "organization:example:*", "0184990a-477b-4fa8-9968-496074483cee" }, &.{ "organization:*", "0184*" } },
        .{ "oidc.vercel.com", &.{"https://vercel.com/example"}, &.{ "", "*", "https://vercel.com/*" } },
    }) |case| {
        const issuer, const closed, const open = case;
        for (closed) |value| try std.testing.expect(!find_shared(issuer).?.is_open(value));
        for (open) |value| try std.testing.expect(find_shared(issuer).?.is_open(value));
    }
}
