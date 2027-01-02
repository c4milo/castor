//! The message for each mistake in a policy of IAM or of a bucket, in a role, and in an identity provider.
const std = @import("std");
const mistake_support = @import("mistake_support.zig");

const Case = mistake_support.Case;
const expect_failure = mistake_support.expect_failure;
const expect_failures = mistake_support.expect_failures;
const expect_success = mistake_support.expect_success;

const github_url = "token.actions.githubusercontent.com";
/// An OIDC and a SAML provider in the account `production`, and the same two in `test`.
const providers =
    \\github = aws.iam_oidc_provider(name = 'github', account = production, url = 'https://token.actions.githubusercontent.com', client_id_list = ['sts.amazonaws.com'])
    \\okta = aws.iam_saml_provider(name = 'okta', account = production, saml_metadata_document = '<' * 1000)
    \\far_github = aws.iam_oidc_provider(name = 'github', account = test, url = 'https://token.actions.githubusercontent.com')
    \\far_okta = aws.iam_saml_provider(name = 'okta', account = test, saml_metadata_document = '<' * 1000)
    \\
;

/// A managed policy with one statement, whose other arguments these are.
fn policy_with(comptime arguments: []const u8) []const u8 {
    return "aws.iam_managed_policy(name = 'x', account = production, statements = [Statement(" ++ arguments ++ ")])";
}

/// A role whose trust policy has one statement with these arguments.
fn trust_with(comptime arguments: []const u8) []const u8 {
    return providers ++ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(" ++ arguments ++ ")])";
}

/// A role that GitHub can assume under these conditions.
fn github_with(comptime conditions: []const u8) []const u8 {
    return trust_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = github)], conditions = {" ++ conditions ++ "}");
}

fn condition_of(comptime operator: []const u8, comptime value: []const u8) []const u8 {
    return policy_with("actions = ['s3:GetObject'], resources = ['*'], conditions = {'" ++ operator ++ "': {'aws:x': ['" ++ value ++ "']}}");
}

fn role_with(comptime arguments: []const u8) []const u8 {
    return "aws.iam_role(name = 'x', account = production, assume_role_policy = trust, " ++ arguments ++ ")";
}

/// The policy of the bucket `files`, whose one statement has these arguments.
fn bucket_policy_with(comptime arguments: []const u8) []const u8 {
    return providers ++ "files = aws.s3_bucket(name = 'files', region = virginia)\naws.s3_bucket_policy(bucket = files, statements = [Statement(" ++ arguments ++ ")])";
}

const read = "actions = ['s3:GetObject'], resources = ['*']";
const in_policy = "aws.iam_managed_policy: for parameter statements[0]";
const in_trust = "aws.iam_role: for parameter assume_role_policy[0]";
const in_bucket = "aws.s3_bucket_policy: for parameter statements[0]";

test "statements" {
    try expect_failures(&.{
        .{ policy_with(read ++ ", not_actions = ['s3:*']"), in_policy ++ ": the statement takes only one of actions and not_actions" },
        .{ policy_with("resources = ['*']"), in_policy ++ ": the statement needs actions or not_actions" },
        .{ policy_with(read ++ ", not_resources = ['*']"), in_policy ++ ": the statement takes only one of resources and not_resources" },
        .{ policy_with("not_actions = ['s3'], resources = ['*']"), in_policy ++ ".not_actions: \"s3\" is not an action such as s3:GetObject" },
        .{ policy_with("actions = ['s3:*'], not_resources = ['files']"), in_policy ++ ".not_resources: \"files\" is not \"*\" or a complete ARN such as arn:aws:s3:::files/*" },
        .{ policy_with(read ++ ", sid = 'read files'"), in_policy ++ ".sid: \"read files\" is not an ID of ASCII letters and digits, such as ReadFiles" },
        .{ policy_with(read ++ ", sid = ''"), in_policy ++ ".sid: \"\" is not an ID of ASCII letters and digits, such as ReadFiles" },
        .{ policy_with(read ++ ", principals = [Principal(aws = '*')]"), in_policy ++ ": the statement takes no principals" },
        .{ "aws.iam_managed_policy(name = 'x', account = production, statements = [Statement(sid = 'A', " ++ read ++ ")] * 2)", "aws.iam_managed_policy: for parameter statements[1]: the policy has a statement with the sid A already" },
        .{ role_with("policies = {'files': [Statement(sid = 'A', " ++ read ++ ")] * 2}"), "aws.iam_role: for parameter policies.files[1]: the policy has a statement with the sid A already" },
        .{ "aws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(sid = 'A', actions = ['sts:AssumeRole'], principal_service = 'ec2.amazonaws.com')] * 2)", "aws.iam_role: for parameter assume_role_policy[1]: the policy has a statement with the sid A already" },
    });
    try expect_success(policy_with("sid = 'Rest1', effect = 'Deny', not_actions = ['s3:*'], not_resources = ['arn:aws:s3:::files']"));
    // For IAM, the sids `A` and `a` are different.
    try expect_success("aws.iam_managed_policy(name = 'x', account = production, statements = [Statement(sid = sid, " ++ read ++ ") for sid in ['A', 'a']])");
}

test "conditions" {
    const in = in_policy ++ ".conditions: ";
    try expect_failures(&.{
        .{ condition_of("StringEqual", "a"), in ++ "\"StringEqual\" is not an operator such as StringEquals or ForAnyValue:StringLikeIfExists" },
        .{ condition_of("NullIfExists", "true"), in ++ "\"NullIfExists\" is not an operator such as StringEquals or ForAnyValue:StringLikeIfExists" },
        .{ condition_of("NumericEquals", "ten"), in ++ "\"ten\", a value of aws:x, is not a number such as 10 or 0.5" },
        .{ condition_of("ForAnyValue:DateLessThanIfExists", "today"), in ++ "\"today\", a value of aws:x, is not a date such as 2026-12-30T00:00:00Z, or the seconds since 1970" },
        .{ condition_of("Bool", "True"), in ++ "\"True\", a value of aws:x, is not \"true\" or \"false\"" },
        .{ condition_of("BinaryEquals", "a"), in ++ "\"a\", a value of aws:x, is not a text in base 64" },
        .{ condition_of("IpAddress", "10.0.0.0/33"), in ++ "\"10.0.0.0/33\", a value of aws:x, is not a block such as 203.0.113.0/24 or 2001:db8::/32" },
        .{ condition_of("ArnLike", "files"), in ++ "\"files\", a value of aws:x, is not a complete ARN such as arn:aws:s3:::files" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'aws:x': ['é'[0:1]]}}"), in ++ "\"\xc3\", a value of aws:x, is not a text in UTF-8 without control characters" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {}}"), in ++ "StringEquals needs a key" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'aws:x': []}}"), in ++ "aws:x needs a value" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'aws:x': ['a'] * 1001}}"), in ++ "1001 elements are more than 1000" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'aws:%d' % i: ['a'] for i in range(1001)}}"), in ++ "1001 elements are more than 1000" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'SourceIp': ['a']}}"), in ++ "\"SourceIp\" is not a key such as aws:SourceIp" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'aws:SourceVpc': ['a'], 'aws:sourcevpc': ['b']}}"), in ++ "aws:SourceVpc and aws:sourcevpc are the same key in StringEquals, because AWS ignores the case of a key" },
        .{ policy_with(read ++ ", conditions = {'StringEquals': {'aws:x': 'a'}}"), "a value: got str, want list[str]" },
    });
    try expect_success(policy_with(read ++ ", conditions = {'StringEquals': {'aws:ResourceTag/cost center': ['a', '']}, 'StringLike': {'aws:resourcetag/cost center': ['${aws:PrincipalTag/team}*']}, 'Null': {'aws:TokenIssueTime': ['false']}}"));
}

test "principals" {
    const in = in_trust ++ ".principals[0]";
    const assume = "actions = ['sts:AssumeRole'], ";
    const needs_one = in ++ ": the principal needs exactly one of service, account, role, oidc_provider, saml_provider, aws and federated";
    try expect_failures(&.{
        .{ trust_with(assume ++ "principals = [Principal()]"), needs_one },
        .{ trust_with(assume ++ "principals = [Principal(account = test, aws = '*')]"), needs_one },
        .{ trust_with(assume ++ "principals = [Principal(account = test), Principal(service = 'ec2')]"), in_trust ++ ".principals[1].service: \"ec2\" is not a service such as ec2.amazonaws.com" },
        .{ trust_with(assume ++ "principals = [Principal(service = '*')]"), in ++ ".service: \"*\" is not a service such as ec2.amazonaws.com" },
        .{ trust_with(assume ++ "principals = [Principal(aws = 'arn:aws:iam::222222222222:role/*')]"), in ++ ".aws: \"arn:aws:iam::222222222222:role/*\" is not \"*\", the ID of an account, or the ARN of an account, a role, a user or a session" },
        .{ trust_with(assume ++ "principals = [Principal(federated = 'example.com')]"), in ++ ".federated: \"example.com\" is not the ARN of an OIDC or SAML provider, or a name such as accounts.google.com" },
        .{ trust_with(assume ++ "principals = [Principal(account = test)], principal_service = 'ec2.amazonaws.com'"), in_trust ++ ": the statement takes only one of principals and principal_service" },
        .{ trust_with(assume ++ "principals = [Principal(aws = '*')]"), in_trust ++ ": the principal \"*\" is everybody on the internet, so the statement needs conditions" },
        .{ trust_with("actions = ['sts:*'], principals = [Principal(aws = '*')], conditions = {'StringEquals': {'aws:PrincipalOrgID': ['o-a']}}"), in_trust ++ ": the principal \"*\" does not say which provider can use sts:AssumeRoleWithWebIdentity" },
        .{ trust_with("actions = ['sts:AssumeRoleWithSAML'], principals = [Principal(aws = '*')], conditions = {'Bool': {'aws:SecureTransport': ['true']}}"), in_trust ++ ": the principal \"*\" does not say which provider can use sts:AssumeRoleWithSAML" },
    });
    for ([_][]const u8{
        trust_with(assume ++ "principals = [Principal(account = test), Principal(role = test_role), Principal(service = 'ec2.amazonaws.com'), Principal(aws = 'arn:aws:iam::444455556666:role/deploy'), Principal(aws = '444455556666')]"),
        trust_with(assume ++ "principals = [Principal(aws = '*')], conditions = {'StringEquals': {'aws:PrincipalOrgID': ['o-a']}}"),
        trust_with(assume ++ "effect = 'Deny', principals = [Principal(aws = '*')]"),
    }) |source| try expect_success(source);
}

test "the actions and the resources of a trust policy" {
    const ec2 = ", principal_service = 'ec2.amazonaws.com'";
    try expect_failures(&.{
        .{ trust_with("not_actions = ['sts:TagSession']" ++ ec2), in_trust ++ ": the statement takes no not_actions, because it needs an action of sts:" },
        .{ trust_with("actions = ['sts:AssumeRole'], not_resources = ['*']" ++ ec2), in_trust ++ ": the statement takes no not_resources" },
        .{ trust_with("actions = ['*']" ++ ec2), in_trust ++ ".actions: \"*\" does not start with sts:, as in sts:AssumeRole" },
        .{ trust_with("actions = ['sts:AssumeRole'], principals = [Principal(oidc_provider = github)]"), in_trust ++ ".principals[0]: the provider needs the action sts:AssumeRoleWithWebIdentity, and cannot use sts:AssumeRole" },
        .{ trust_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(saml_provider = okta)]"), in_trust ++ ".principals[0]: the provider needs the action sts:AssumeRoleWithSAML, and cannot use sts:AssumeRoleWithWebIdentity" },
        .{ trust_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = far_github)]"), in_trust ++ ".principals[0]: the provider is in the account 333333333333, and the role in 222222222222" },
        .{ trust_with("actions = ['sts:AssumeRoleWithSAML'], principals = [Principal(saml_provider = far_okta)]"), in_trust ++ ".principals[0]: the provider is in the account 333333333333, and the role in 222222222222" },
        .{ trust_with("actions = ['sts:AssumeRoleWithSAML'], principals = [Principal(federated = 'arn:aws:iam::333333333333:saml-provider/okta')]"), in_trust ++ ".principals[0]: the provider is in the account 333333333333, and the role in 222222222222" },
    });
    for ([_][]const u8{
        trust_with("actions = ['sts:AssumeRoleWithSAML', 'sts:TagSession'], principals = [Principal(saml_provider = okta)], conditions = {'StringEquals': {'SAML:aud': ['https://signin.aws.amazon.com/saml']}}"),
        // A statement of its own can let the provider set the tags of the session.
        trust_with("actions = ['sts:TagSession'], principals = [Principal(oidc_provider = github)]"),
        trust_with("actions = ['sts:AssumeRole'], effect = 'Deny', principals = [Principal(oidc_provider = github)]"),
        trust_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(federated = 'accounts.google.com')], conditions = {'StringEquals': {'accounts.google.com:aud': ['a']}}"),
        trust_with("actions = ['STS:assumerole']" ++ ec2),
    }) |source| try expect_success(source);
}

test "a trust policy for GitHub names an owner" {
    const missing = in_trust ++ ": without a StringEquals or StringLike condition on " ++ github_url ++ ":sub, any repository on GitHub could assume the role. An operator with IfExists or ForAllValues does not count";
    const audience = "'StringEquals': {'" ++ github_url ++ ":aud': ['sts.amazonaws.com']}";
    try expect_failures(&.{
        .{ github_with(""), missing },
        .{ github_with(audience), missing },
        .{ github_with("'StringEquals': {'" ++ github_url ++ ":job_workflow_ref': ['octo-org/a/.github/workflows/b.yml@refs/heads/main']}"), missing },
        // Each of these also holds for a token that has another `sub`, or none.
        .{ github_with("'StringNotEquals': {'" ++ github_url ++ ":sub': ['repo:octo-org/octo-repo:pull_request']}"), missing },
        .{ github_with("'StringLikeIfExists': {'" ++ github_url ++ ":sub': ['repo:octo-org/octo-repo:*']}"), missing },
        .{ github_with("'ForAllValues:StringLike': {'" ++ github_url ++ ":sub': ['repo:octo-org/octo-repo:*']}"), missing },
        .{ github_with("'Null': {'" ++ github_url ++ ":sub': ['false']}"), missing },
        // The ARN of a provider that no file declares, and an action with a wildcard.
        .{ trust_with("actions = ['sts:AssumeRole*'], principals = [Principal(federated = 'arn:aws:iam::222222222222:oidc-provider/Token.actions.githubusercontent.com')]"), missing },
        // A slash at the end of the URL.
        .{ "slash = aws.iam_oidc_provider(name = 'slash', account = production, url = 'https://token.actions.githubusercontent.com/')\naws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = slash)])])", missing },
    });
    inline for (.{ "*", "?*", "", "repo:*", "repo:octo*", "repo:*/octo-repo:ref:refs/heads/main", "environment:production" }) |value| {
        const open = in_trust ++ ".conditions: with the value \"" ++ value ++ "\" of " ++ github_url ++ ":sub, any repository on GitHub could assume the role. Start with the complete name of the owner, as in repo:octo-org/octo-repo:*";
        try expect_failure(github_with("'StringLike': {'" ++ github_url ++ ":sub': ['" ++ value ++ "']}"), open);
        try expect_failure(github_with("'StringLike': {'" ++ github_url ++ ":sub': ['repo:octo-org/octo-repo:*', '" ++ value ++ "']}"), open);
        try expect_failure(github_with("'StringEquals': {'" ++ github_url ++ ":sub': ['" ++ value ++ "']}"), open);
    }
    for ([_][]const u8{
        github_with(audience ++ ", 'StringLike': {'" ++ github_url ++ ":sub': ['repo:octo-org/octo-repo:*']}"),
        github_with("'StringEquals': {'" ++ github_url ++ ":sub': ['repo:octo-org@123456/octo-repo@456789:ref:refs/heads/main']}"),
        github_with("'ForAnyValue:StringEqualsIgnoreCase': {'TOKEN.actions.githubusercontent.com:SUB': ['repo:octo-org/octo-repo:environment:production']}"),
        github_with("'StringLike': {'" ++ github_url ++ ":sub': ['repo:octo-org/*']}"),
        // Both conditions must hold, so the second one limits the first.
        github_with("'StringLike': {'" ++ github_url ++ ":sub': ['*']}, 'StringEquals': {'" ++ github_url ++ ":sub': ['repo:octo-org/octo-repo:pull_request']}"),
    }) |source| try expect_success(source);
}

test "a trust policy for GitHub has no value that no token can have" {
    const start = "'StringEquals': {'" ++ github_url ++ ":sub': ['";
    const with_wildcard = "repo:octo-org/octo-repo:*";
    const message = in_trust ++ ".conditions.StringEquals: no token has exactly the value \"" ++ with_wildcard ++ "\" of " ++ github_url ++ ":sub, because StringEquals takes no wildcard";
    const like = "'StringLike': {'" ++ github_url ++ ":sub': ['" ++ with_wildcard ++ "']}, ";
    try expect_failure(github_with(start ++ with_wildcard ++ "']}"), message);
    // The name of an environment can have the character.
    try expect_success(github_with(start ++ "repo:octo-org/octo-repo:environment:*']}"));
    // castor does not know the characters of the other keys.
    try expect_success(github_with(like ++ "'StringEquals': {'" ++ github_url ++ ":job_workflow_ref': ['octo-org/a/*']}"));
    // No token has the value, so StringNotEquals matches every token.
    try expect_success(github_with(like ++ "'StringNotEquals': {'" ++ github_url ++ ":sub': ['" ++ with_wildcard ++ "']}"));
}

/// A role that GitLab can assume when `sub` is like this value.
fn gitlab_with(comptime value: []const u8) []const u8 {
    return "gitlab = aws.iam_oidc_provider(name = 'gitlab', account = production, url = 'https://gitlab.com')\naws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = gitlab)], conditions = {'StringLike': {'gitlab.com:sub': ['" ++ value ++ "']}})])";
}

test "a trust policy for another shared provider limits its customers" {
    const cognito = "actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(federated = 'cognito-identity.amazonaws.com')]";
    const google = "actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(federated = 'accounts.google.com')]";
    const aud = "cognito-identity.amazonaws.com:aud";
    try expect_failures(&.{
        .{ trust_with(cognito), in_trust ++ ": without a StringEquals or StringLike condition on " ++ aud ++ ", any customer of the provider could assume the role. An operator with IfExists or ForAllValues does not count" },
        .{ trust_with(cognito ++ ", conditions = {'StringLike': {'" ++ aud ++ "': ['*']}}"), in_trust ++ ".conditions: with the value \"*\" of " ++ aud ++ ", any customer of the provider could assume the role. Use a complete value, without a wildcard or a variable" },
        .{ gitlab_with("project_path:*:ref_type:branch:ref:main"), in_trust ++ ".conditions: with the value \"project_path:*:ref_type:branch:ref:main\" of gitlab.com:sub, any customer of the provider could assume the role. Start with the complete name of the group, as in project_path:group/project:*" },
        .{ trust_with(google), in_trust ++ ": without a StringEquals or StringLike condition on accounts.google.com:aud, any user of the provider could assume the role. An operator with IfExists or ForAllValues does not count" },
        .{
            "gitlab = aws.iam_oidc_provider(name = 'gitlab', account = production, url = 'https://gitlab.com')\naws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = gitlab)])])",
            in_trust ++ ": without a StringEquals or StringLike condition on gitlab.com:sub, any customer of the provider could assume the role. An operator with IfExists or ForAllValues does not count",
        },
    });
    try expect_success(trust_with(cognito ++ ", conditions = {'StringEquals': {'" ++ aud ++ "': ['us-east-1:a']}}"));
    try expect_success(trust_with(google ++ ", conditions = {'StringEquals': {'accounts.google.com:sub': ['116901472449769814821']}}"));
    try expect_success(gitlab_with("project_path:group/project:*"));
    // A provider with one customer needs no condition.
    try expect_success("own = aws.iam_oidc_provider(name = 'own', account = production, url = 'https://oidc.example.com')\naws.iam_role(name = 'x', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = own)])])");
}

fn oidc_with(comptime arguments: []const u8) []const u8 {
    return "aws.iam_oidc_provider(name = 'x', account = production, " ++ arguments ++ ")";
}

fn saml_with(comptime document: []const u8) []const u8 {
    return "aws.iam_saml_provider(name = 'x', account = production, saml_metadata_document = " ++ document ++ ")";
}

test "identity providers" {
    const url = "url = 'https://a.example.com', ";
    const not_url = " is not an https URL without a port or a query, of 255 characters or fewer";
    try expect_failures(&.{
        .{ oidc_with("url = 'http://a.example.com'"), "aws.iam_oidc_provider: for parameter url: \"http://a.example.com\"" ++ not_url },
        .{ oidc_with("url = 'https://a.example.com:443'"), "aws.iam_oidc_provider: for parameter url: \"https://a.example.com:443\"" ++ not_url },
        .{ oidc_with(url ++ "client_id_list = ['']"), "aws.iam_oidc_provider: for parameter client_id_list[0]: the text is empty" },
        .{ oidc_with(url ++ "client_id_list = ['a' * 256]"), "aws.iam_oidc_provider: for parameter client_id_list[0]: the text has 256 characters, and the limit is 255" },
        .{ oidc_with(url ++ "client_id_list = ['a'] * 2"), "aws.iam_oidc_provider: for parameter client_id_list[1]: the list has it already" },
        .{ oidc_with(url ++ "client_id_list = ['%d' % i for i in range(101)]"), "aws.iam_oidc_provider: for parameter client_id_list: 101 elements are more than 100" },
        .{ oidc_with(url ++ "thumbprint_list = ['a' * 39]"), "aws.iam_oidc_provider: for parameter thumbprint_list[0]: \"" ++ "a" ** 39 ++ "\" is not a SHA-1 hash of 40 hexadecimal digits" },
        .{ oidc_with(url ++ "thumbprint_list = ['g' * 40]"), "aws.iam_oidc_provider: for parameter thumbprint_list[0]: \"" ++ "g" ** 40 ++ "\" is not a SHA-1 hash of 40 hexadecimal digits" },
        .{ oidc_with(url ++ "thumbprint_list = ['a' * 40] * 2"), "aws.iam_oidc_provider: for parameter thumbprint_list[1]: the list has it already" },
        .{ oidc_with(url ++ "thumbprint_list = ['%d' % i * 40 for i in range(6)]"), "aws.iam_oidc_provider: for parameter thumbprint_list: 6 elements are more than 5" },
        .{ oidc_with(url ++ "tags = {'team': 'aws:x'}"), "aws.iam_oidc_provider: for parameter tags: the value of team starts with aws:, which AWS keeps for itself" },
        .{ providers ++ comptime oidc_with("url = 'https://token.actions.githubusercontent.com'"), "aws.iam_oidc_provider: for parameter url: github has this URL already, and an account can have it only once" },
        .{ providers ++ "aws.iam_oidc_provider(name = 'github', account = production, url = 'https://a.example.com')", "aws.iam_oidc_provider: a.star:22:31 already declares one with the same name" },
        .{ "aws.iam_saml_provider(name = 'a b', account = production, saml_metadata_document = '<' * 1000)", "aws.iam_saml_provider: for parameter name: \"a b\" can have only ASCII letters, digits and these characters: ._-" },
        .{ "aws.iam_saml_provider(name = 'a' * 129, account = production, saml_metadata_document = '<' * 1000)", "aws.iam_saml_provider: for parameter name: the text has 129 characters, and the limit is 128" },
        .{ saml_with("'<' * 999"), "aws.iam_saml_provider: for parameter saml_metadata_document: the text has 999 characters, which is not between 1000 and 1048576" },
        .{ saml_with("'<' * 1048577"), "aws.iam_saml_provider: for parameter saml_metadata_document: the text has 1048577 characters, which is not between 1000 and 1048576" },
        .{ saml_with("'é'[0:1] * 1000"), "aws.iam_saml_provider: for parameter saml_metadata_document: the text is not UTF-8" },
        .{ "aws.iam_saml_provider(name = 'x', account = production, saml_metadata_document = '<' * 1000, tags = {'team': 'aws:x'})", "aws.iam_saml_provider: for parameter tags: the value of team starts with aws:, which AWS keeps for itself" },
    });
    try expect_success(oidc_with(url ++ "client_id_list = ['%d' % i for i in range(100)], thumbprint_list = ['%d' % i * 40 for i in range(5)]"));
    try expect_success(saml_with("'<a>\\n' * 250"));
}

test "the path, the description, the session and the boundary of IAM resources" {
    const path = " is not a path such as /teams/storage/, of 512 characters or fewer";
    const boundary = "limit = aws.iam_managed_policy(name = 'limit', account = test, statements = [Statement(" ++ read ++ ")])\n";
    try expect_failures(&.{
        .{ role_with("path = 'teams'"), "aws.iam_role: for parameter path: \"teams\"" ++ path },
        .{ "aws.iam_instance_profile(name = 'x', role = role, path = '/teams')", "aws.iam_instance_profile: for parameter path: \"/teams\"" ++ path },
        .{ "aws.iam_managed_policy(name = 'x', account = production, path = '/a*/', statements = [Statement(" ++ read ++ ")])", "aws.iam_managed_policy: for parameter path: \"/a*/\"" ++ path },
        .{ role_with("description = 'a' * 1001"), "aws.iam_role: for parameter description: the text has 1001 characters, and the limit is 1000" },
        .{ role_with("description = '日'"), "aws.iam_role: for parameter description: \"日\" has a character that is not in Latin-1" },
        .{ "aws.iam_managed_policy(name = 'x', account = production, description = 'a' * 1001, statements = [Statement(" ++ read ++ ")])", "aws.iam_managed_policy: for parameter description: the text has 1001 characters, and the limit is 1000" },
        .{ role_with("max_session_duration = 3599"), "aws.iam_role: for parameter max_session_duration: 3599 is not between 3600 and 43200" },
        .{ role_with("max_session_duration = 43201"), "aws.iam_role: for parameter max_session_duration: 43201 is not between 3600 and 43200" },
        .{ boundary ++ comptime role_with("permissions_boundary = limit"), "aws.iam_role: for parameter permissions_boundary: limit is in another account" },
        .{ boundary ++ comptime role_with("permissions_boundary = limit, permissions_boundary_arn = 'arn:aws:iam::aws:policy/A'"), "aws.iam_role: the role takes only one of permissions_boundary and permissions_boundary_arn" },
        .{ role_with("permissions_boundary_arn = 'A'"), "aws.iam_role: for parameter permissions_boundary_arn: \"A\" is not an ARN such as arn:aws:iam::aws:policy/ReadOnlyAccess" },
        .{ role_with("permissions_boundary_arn = 'arn:aws:iam::333333333333:policy/A'"), "aws.iam_role: for parameter permissions_boundary_arn: arn:aws:iam::333333333333:policy/A is not a policy of AWS or of the account 222222222222" },
    });
    try expect_success(role_with("path = '/teams/', description = 'é' * 1000, max_session_duration = 43200, permissions_boundary_arn = 'arn:aws:iam::222222222222:policy/teams/A'"));
    try expect_success("limit = aws.iam_managed_policy(name = 'limit', account = production, path = '/teams/', description = '日', statements = [Statement(" ++ read ++ ")])\n" ++ comptime role_with("permissions_boundary = limit, max_session_duration = 3600"));
}

/// The arguments of a policy whose JSON has this many bytes. The resource has a space, which counts here.
fn bucket_policy_of(comptime bytes: usize) []const u8 {
    const others = "{'Version':'2012-10-17','Statement':[{'Effect':'Allow','Principal':{'AWS':'111122223333'},'Action':['s3:GetObject'],'Resource':['arn:aws:s3:::files/ ']}]}".len;
    return bucket_policy_with(std.fmt.comptimePrint("principals = [Principal(aws = '111122223333')], actions = ['s3:GetObject'], resources = ['arn:aws:s3:::files/ ' + 'a' * {d}]", .{bytes - others}));
}

const open_block = "block_public_policy = False, restrict_public_buckets = False";

/// A statement for everybody, in the policy of a bucket with these parts of the public access block.
fn public_policy_with(comptime block: []const u8, comptime arguments: []const u8) []const u8 {
    return "files = aws.s3_bucket(name = 'files', region = virginia, public_access_block_configuration = PublicAccessBlockConfiguration(" ++ block ++ "))\naws.s3_bucket_policy(bucket = files, statements = [Statement(principals = [Principal(aws = '*')], " ++ arguments ++ ")])";
}

test "the policy of a bucket" {
    const everybody = ": the principal \"*\" is everybody on the internet";
    const only_objects = everybody ++ ", so without conditions the statement can allow only s3:GetObject, for objects";
    const who = "principals = [Principal(account = test)], ";
    const arn = " is not arn:aws:s3:::files, or that ARN with / and the key of its objects";
    const objects = "resources = ['arn:aws:s3:::files/*']";
    try expect_failures(&.{
        .{ "files = aws.s3_bucket(name = 'files', region = virginia)\naws.s3_bucket_policy(bucket = files, statements = [])", "aws.s3_bucket_policy: for parameter statements: the policy needs a statement" },
        .{ bucket_policy_with("actions = ['s3:GetObject'], " ++ objects), in_bucket ++ ": the statement needs principals or principal_service" },
        .{ bucket_policy_with(who ++ "actions = ['s3:GetObject']"), in_bucket ++ ": the statement needs resources or not_resources" },
        .{ bucket_policy_with(who ++ "actions = ['ec2:RunInstances'], " ++ objects), in_bucket ++ ".actions: \"ec2:RunInstances\" does not start with s3:, as in s3:GetObject" },
        .{ bucket_policy_with(who ++ "not_actions = ['ec2:RunInstances'], " ++ objects), in_bucket ++ ".not_actions: \"ec2:RunInstances\" does not start with s3:, as in s3:GetObject" },
        .{ bucket_policy_with(who ++ "actions = ['s3:*'], resources = ['*']"), in_bucket ++ ".resources: \"*\"" ++ arn },
        .{ bucket_policy_with(who ++ "actions = ['s3:*'], resources = ['arn:aws:s3:::files', 'arn:aws:s3:::files-2/*']"), in_bucket ++ ".resources: \"arn:aws:s3:::files-2/*\"" ++ arn },
        .{ bucket_policy_with(who ++ "actions = ['s3:*'], not_resources = ['arn:aws-cn:s3:::files']"), in_bucket ++ ".not_resources: \"arn:aws-cn:s3:::files\"" ++ arn },
        .{ bucket_policy_with("principals = [Principal(aws = '*')], actions = ['s3:GetObject'], " ++ objects), in_bucket ++ everybody ++ ", and the bucket files blocks public access" },
        .{ public_policy_with("block_public_policy = False", "actions = ['s3:GetObject'], " ++ objects), in_bucket ++ everybody ++ ", and the bucket files blocks public access" },
        .{ public_policy_with("restrict_public_buckets = False", "actions = ['s3:GetObject'], " ++ objects), in_bucket ++ everybody ++ ", and the bucket files blocks public access" },
        .{ public_policy_with(open_block, "actions = ['s3:PutObject'], " ++ objects), in_bucket ++ only_objects },
        .{ public_policy_with(open_block, "actions = ['s3:GetObject', 's3:*'], " ++ objects), in_bucket ++ only_objects },
        .{ public_policy_with(open_block, "actions = ['s3:Get*'], " ++ objects), in_bucket ++ only_objects },
        .{ public_policy_with(open_block, "not_actions = ['s3:GetObject'], " ++ objects), in_bucket ++ only_objects },
        .{ public_policy_with(open_block, "actions = ['s3:GetObject'], resources = ['arn:aws:s3:::files/*', 'arn:aws:s3:::files']"), in_bucket ++ only_objects },
        .{ public_policy_with(open_block, "actions = ['s3:GetObject'], not_resources = ['arn:aws:s3:::files/private/*']"), in_bucket ++ only_objects },
        .{ bucket_policy_with("principals = [Principal(oidc_provider = github)], actions = ['s3:GetObject'], " ++ objects), in_bucket ++ ".principals[0]: only assume_role_policy takes a provider. Name the role that its users assume" },
        .{ comptime bucket_policy_with(who ++ "actions = ['s3:GetObject'], " ++ objects) ++ "\naws.s3_bucket_policy(bucket = files, statements = [Statement(principals = [Principal(role = role)], actions = ['s3:*'], " ++ objects ++ ")])", "aws.s3_bucket_policy: a.star:27:21 already declares one with the same bucket" },
        .{ "files = aws.s3_bucket(name = 'files', region = virginia)\naws.s3_bucket_policy(bucket = files, statements = [Statement(sid = 'A', " ++ who ++ "actions = ['s3:*'], " ++ objects ++ ")] * 2)", "aws.s3_bucket_policy: for parameter statements[1]: the policy has a statement with the sid A already" },
        .{ bucket_policy_of(20481), "aws.s3_bucket_policy: for parameter statements: the JSON has 20481 bytes, and the limit is 20480" },
    });
    for ([_][]const u8{
        bucket_policy_of(20480),
        public_policy_with(open_block, "actions = ['s3:GetObject'], resources = ['arn:aws:s3:::files/iso/*']"),
        // S3 does not call this policy public, so the block can stay on.
        bucket_policy_with("principals = [Principal(aws = '*')], actions = ['s3:GetObject'], " ++ objects ++ ", conditions = {'IpAddress': {'aws:SourceIp': ['203.0.113.10/32']}}"),
        bucket_policy_with("principal_service = 'logging.s3.amazonaws.com', actions = ['s3:PutObject'], " ++ objects ++ ", conditions = {'StringEquals': {'aws:SourceAccount': ['222222222222']}}"),
        bucket_policy_with("effect = 'Deny', principals = [Principal(aws = '*')], actions = ['*'], resources = ['arn:aws:s3:::files', 'arn:aws:s3:::files/*'], conditions = {'Bool': {'aws:SecureTransport': ['false']}}"),
        "china = aws.account(name = 'china', id = '444455556666')\nbeijing = aws.region(account = china, name = 'cn-north-1')\nfiles = aws.s3_bucket(name = 'files', region = beijing)\naws.s3_bucket_policy(bucket = files, statements = [Statement(principals = [Principal(account = china)], actions = ['s3:*'], resources = ['arn:aws-cn:s3:::files'])])",
    }) |source| try expect_success(source);
}

test {
    _ = @import("account_role_test.zig");
}
