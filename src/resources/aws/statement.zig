//! `Statement`, a rule of an IAM policy, and `Principal`, who the rule is for. This file has the checks that hold for every
//! kind of policy. The file of each kind has the others.
const std = @import("std");
const alondra = @import("alondra");
const arn_module = @import("arn.zig");
const condition = @import("condition.zig");
const dique = @import("dique");
const iam = @import("iam.zig");
const iam_provider = @import("iam_provider.zig");
const location = @import("location.zig");
const ResourceList = @import("../resource_list.zig").ResourceList;
const scope_module = @import("../scope.zig");

const Arn = arn_module.Arn;
const Error = alondra.Error;
const Handle = alondra.Handle;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

pub const Effect = enum { Allow, Deny };

/// Everybody, also without credentials.
const everybody = "*";

pub const everybody_problem = "the principal \"*\" is everybody on the internet";
pub const everybody_help = "Add conditions that say who, as in {\"StringEquals\": {\"aws:PrincipalOrgID\": [\"o-example\"]}}";

/// The providers that AWS knows without a resource. The names are those of `Principal` in the IAM User Guide.
const builtin_providers = [_][]const u8{ "cognito-identity.amazonaws.com", "www.amazon.com", "graph.facebook.com", "accounts.google.com" };

const oidc_provider_prefix = "oidc-provider/";
const saml_provider_prefix = "saml-provider/";

/// One rule of an IAM policy.
pub const Statement = struct {
    sid: ?[]const u8 = null,
    effect: Effect = .Allow,
    /// Such as `s3:GetObject`.
    actions: []const []const u8 = &.{},
    /// Every action but these.
    not_actions: []const []const u8 = &.{},
    /// The ARNs that the actions apply to. A trust policy has none, because it applies to its role.
    resources: []const []const u8 = &.{},
    /// Every resource but these.
    not_resources: []const []const u8 = &.{},
    /// Only a trust policy and the policy of a bucket have principals.
    principals: []const Principal = &.{},
    /// Short for one principal with `service`, such as `ec2.amazonaws.com`.
    principal_service: ?[]const u8 = null,
    conditions: condition.Conditions = condition.no_conditions,

    const action_rule: Rule = .{ .format = .{ .is_valid = is_action, .description = "an action such as s3:GetObject" } };
    const resource_rule: Rule = .{ .format = .{ .is_valid = is_resource, .description = "\"*\" or a complete ARN such as arn:aws:s3:::files/*" } };

    pub const rules = .{
        .sid = Rule{ .format = .{ .is_valid = is_sid, .description = "an ID of ASCII letters and digits, such as ReadFiles" } },
        .principal_service = service_rule,
        .actions = action_rule,
        .not_actions = action_rule,
        .resources = resource_rule,
        .not_resources = resource_rule,
    };

    pub fn has_principal(statement: Statement) bool {
        return statement.principals.len > 0 or statement.principal_service != null;
    }

    /// Checks what `check_form` does, and refuses a statement that lets everybody in without a condition.
    pub fn check(statement: Statement, scope: Scope, earlier: []const Statement) Error!void {
        try statement.check_form(scope, earlier);
        if (statement.is_unconditional_for_everybody()) return scope.fail_with_help(everybody_help, everybody_problem ++ ", so the statement needs conditions", .{});
    }

    /// Checks what holds in every policy: the sid, the actions, the form of the principals, and the conditions. `earlier`
    /// has the statements before this one in its policy.
    pub fn check_form(statement: Statement, scope: Scope, earlier: []const Statement) Error!void {
        try statement.check_sid(scope, earlier);
        if (statement.actions.len > 0 and statement.not_actions.len > 0) return scope.fail("the statement takes only one of actions and not_actions", .{});
        if (statement.actions.len + statement.not_actions.len == 0) return scope.fail("the statement needs actions or not_actions", .{});
        if (statement.principals.len > 0 and statement.principal_service != null) return scope.fail("the statement takes only one of principals and principal_service", .{});
        for (statement.principals, 0..) |principal, index| try principal.check(scope.at(.{ .list = "principals", .index = index }));
        try condition.check(scope, statement.conditions);
    }

    /// Whether the statement gives access to each person on the internet.
    pub fn is_unconditional_for_everybody(statement: Statement) bool {
        return statement.lets_everybody_in() and statement.conditions.entries.len == 0;
    }

    fn check_sid(statement: Statement, scope: Scope, earlier: []const Statement) Error!void {
        const sid = statement.sid orelse return;
        for (earlier) |other| {
            if (std.mem.eql(u8, other.sid orelse continue, sid)) return scope.fail("the policy has a statement with the sid {s} already", .{sid});
        }
    }

    pub fn check_resources(statement: Statement, scope: Scope) Error!void {
        if (statement.resources.len > 0 and statement.not_resources.len > 0) return scope.fail("the statement takes only one of resources and not_resources", .{});
        if (statement.resources.len + statement.not_resources.len == 0) return scope.fail("the statement needs resources or not_resources", .{});
    }

    pub fn lets_everybody_in(statement: Statement) bool {
        if (statement.effect == .Deny) return false;
        for (statement.principals) |principal| {
            if (principal.aws != null and std.mem.eql(u8, principal.aws.?, everybody)) return true;
        }
        return false;
    }
};

const service_rule: Rule = .{ .format = .{ .is_valid = is_service, .description = "a service such as ec2.amazonaws.com" } };

/// Who a statement is for. Exactly one field says so.
pub const Principal = struct {
    /// A service of AWS, such as `ec2.amazonaws.com`.
    service: ?[]const u8 = null,
    /// The policies of the account decide which of its users and roles get the access.
    account: ?Handle(location.Account) = null,
    role: ?Handle(iam.IamRole) = null,
    /// The people or programs that the provider knows. Only a trust policy takes a provider.
    oidc_provider: ?Handle(iam_provider.IamOidcProvider) = null,
    saml_provider: ?Handle(iam_provider.IamSamlProvider) = null,
    /// A principal that no file declares: the ID of an account, an ARN, or `*` for everybody.
    aws: ?[]const u8 = null,
    /// A provider that no file declares: its ARN, or a name such as `accounts.google.com`.
    federated: ?[]const u8 = null,

    pub const rules = .{
        .service = service_rule,
        .aws = Rule{ .format = .{ .is_valid = is_aws_principal, .description = "\"*\", the ID of an account, or the ARN of an account, a role, a user or a session" } },
        .federated = Rule{ .format = .{ .is_valid = is_provider, .description = "the ARN of an OIDC or SAML provider, or a name such as accounts.google.com" } },
    };

    /// The keys of `Principal` in the JSON of a policy.
    pub const Kind = enum { AWS, Federated, Service };

    fn check(principal: Principal, scope: Scope) Error!void {
        var count: usize = 0;
        inline for (@typeInfo(Principal).@"struct".fields) |field| count += @intFromBool(@field(principal, field.name) != null);
        if (count != 1) return scope.fail("the principal needs exactly one of service, account, role, oidc_provider, saml_provider, aws and federated", .{});
    }

    pub fn kind(principal: Principal) Kind {
        if (principal.service != null) return .Service;
        return if (principal.oidc_provider != null or principal.saml_provider != null or principal.federated != null) .Federated else .AWS;
    }

    /// Writes the ARN of a principal that a file declares: an account, a role or a provider.
    pub fn write_arn(principal: Principal, resources: *const ResourceList, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        if (principal.account) |handle| {
            try write_arn_start(resources, handle, writer);
            return writer.writeAll("root");
        }
        if (principal.role) |handle| {
            const role = resources.get(handle);
            try write_arn_start(resources, role.account, writer);
            return writer.print("role{s}{s}", .{ role.path orelse "/", role.name });
        }
        if (principal.oidc_provider) |handle| {
            const provider = resources.get(handle);
            try write_arn_start(resources, provider.account, writer);
            return writer.print(oidc_provider_prefix ++ "{s}", .{provider.issuer()});
        }
        const provider = resources.get(principal.saml_provider.?);
        try write_arn_start(resources, provider.account, writer);
        try writer.print(saml_provider_prefix ++ "{s}", .{provider.name});
    }

    /// The URL of an OIDC provider without `https://`, as the keys of its conditions have it. Null for another principal.
    pub fn issuer(principal: Principal, resources: *const ResourceList) ?[]const u8 {
        if (principal.oidc_provider) |handle| return resources.get(handle).issuer();
        const text = principal.federated orelse return null;
        const arn = Arn.parse(text) orelse return text;
        return std.mem.cutPrefix(u8, arn.resource, oidc_provider_prefix);
    }
};

fn write_arn_start(resources: *const ResourceList, account: Handle(location.Account), writer: *std.Io.Writer) std.Io.Writer.Error!void {
    try writer.print("arn:{t}:iam::{s}:", .{ location.partition_of(resources, account), resources.get(account).id });
}

fn is_sid(text: []const u8) bool {
    return text.len > 0 and text_module.has_only(text, std.ascii.isAlphanumeric, "");
}

/// Whether the text has the form `<service>.amazonaws.com`. China has `amazonaws.com.cn`.
fn is_service(text: []const u8) bool {
    const name = std.mem.cutSuffix(u8, text, ".amazonaws.com") orelse std.mem.cutSuffix(u8, text, ".amazonaws.com.cn") orelse return false;
    return name.len > 0 and text_module.has_only(name, text_module.is_lower_or_digit, ".-");
}

/// Whether the text is `*` or has the form `<service>:<action>`. The action can have `*` and `?` for other characters.
fn is_action(text: []const u8) bool {
    if (std.mem.eql(u8, text, "*")) return true;
    const service, const action = std.mem.cutScalar(u8, text, ':') orelse return false;
    if (service.len == 0 or action.len == 0) return false;
    return text_module.has_only(service, std.ascii.isAlphanumeric, "-") and text_module.has_only(action, std.ascii.isAlphanumeric, "*?");
}

fn is_resource(text: []const u8) bool {
    return std.mem.eql(u8, text, "*") or Arn.parse(text) != null;
}

fn is_aws_principal(text: []const u8) bool {
    if (std.mem.eql(u8, text, everybody) or location.is_account_id(text)) return true;
    const arn = Arn.parse_exact(text) orelse return false;
    if (arn.region.len > 0 or !location.is_account_id(arn.account)) return false;
    if (std.mem.eql(u8, arn.service, "sts")) return has_name_after(arn.resource, &.{ "assumed-role/", "federated-user/" });
    if (!std.mem.eql(u8, arn.service, "iam")) return false;
    return std.mem.eql(u8, arn.resource, "root") or has_name_after(arn.resource, &.{ "role/", "user/" });
}

fn is_provider(text: []const u8) bool {
    for (builtin_providers) |name| {
        if (std.mem.eql(u8, text, name)) return true;
    }
    const arn = Arn.parse_exact(text) orelse return false;
    if (!std.mem.eql(u8, arn.service, "iam") or arn.region.len > 0 or !location.is_account_id(arn.account)) return false;
    return has_name_after(arn.resource, &.{ oidc_provider_prefix, saml_provider_prefix });
}

fn has_name_after(text: []const u8, prefixes: []const []const u8) bool {
    for (prefixes) |prefix| {
        const name = std.mem.cutPrefix(u8, text, prefix) orelse continue;
        return name.len > 0 and name[name.len - 1] != '/';
    }
    return false;
}

test "the principals of AWS" {
    for ([_][]const u8{ "*", "111122223333", "arn:aws:iam::111122223333:root", "arn:aws-cn:iam::111122223333:role/teams/web", "arn:aws:iam::111122223333:user/ana", "arn:aws:sts::111122223333:assumed-role/web/i-1" }) |text| try std.testing.expect(is_aws_principal(text));
    for ([_][]const u8{ "", "1111", "arn:aws:iam::111122223333:role/*", "arn:aws:iam::*:root", "arn:aws:iam::111122223333:role/", "arn:aws:iam::111122223333:group/a", "arn:aws:iam::1:root", "arn:aws:iam:us-east-1:111122223333:root", "arn:aws:s3:::files", "arn:aws:sts::111122223333:root", "ec2.amazonaws.com" }) |text| try std.testing.expect(!is_aws_principal(text));
}

test "the providers of OIDC and SAML" {
    for ([_][]const u8{ "accounts.google.com", "arn:aws:iam::111122223333:oidc-provider/oidc.example.com/a", "arn:aws:iam::111122223333:saml-provider/okta" }) |text| try std.testing.expect(is_provider(text));
    for ([_][]const u8{ "", "example.com", "*", "arn:aws:iam::111122223333:oidc-provider/", "arn:aws:iam::111122223333:oidc-provider/*", "arn:aws:iam::111122223333:role/a", "arn:aws:iam:::oidc-provider/a.com" }) |text| try std.testing.expect(!is_provider(text));
}
