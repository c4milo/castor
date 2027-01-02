//! The headline, the note and the help that castor has for a mistake in place of the words of its message.
const mistake_support = @import("mistake_support.zig");

const expect_parts = mistake_support.expect_parts;

fn role_with(comptime statement: []const u8) []const u8 {
    return "aws.iam_role(name = 'web', account = production, assume_role_policy = [Statement(" ++ statement ++ ")])";
}

const github = "github = aws.iam_oidc_provider(name = 'github', account = production, url = 'https://token.actions.githubusercontent.com')\n";

/// A role that GitHub can assume under these conditions.
fn github_with(comptime conditions: []const u8) []const u8 {
    return github ++ comptime role_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = github)], conditions = {" ++ conditions ++ "}");
}

/// A role that GitHub can assume when `sub` is like this value.
fn github_with_sub(comptime value: []const u8) []const u8 {
    return github_with("'StringLike': {'token.actions.githubusercontent.com:sub': ['" ++ value ++ "']}");
}

test "a trust policy that lets others in" {
    const headline = "Any repository on GitHub could assume the role";
    const help = "Start with the complete name of the owner, as in repo:octo-org/octo-repo:*";
    try expect_parts(github_with_sub("repo:octo*"), .{ .headline = headline, .note = "\"repo:octo*\" has a wildcard before the end of the name", .help = help });
    inline for (.{ "*", "environment:production", "repo:${aws:username}/a" }) |value| {
        try expect_parts(github_with_sub(value), .{ .headline = headline, .note = "\"" ++ value ++ "\" does not say which customer", .help = help });
    }
    try expect_parts(github_with_sub(""), .{ .headline = "The value of token.actions.githubusercontent.com:sub is empty", .note = "no token has an empty value", .help = help });
    try expect_parts(role_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(federated = 'accounts.google.com')], conditions = {'StringEquals': {'accounts.google.com:sub': ['']}}"), .{ .headline = "The value of accounts.google.com:sub is empty", .note = "no token has an empty value", .help = "Use a complete value, without a wildcard or a variable" });
    // StringEquals takes the wildcard for a plain character.
    const equals = "actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = github)], conditions = {'StringEquals': {'token.actions.githubusercontent.com:sub': ['";
    try expect_parts(github ++ comptime role_with(equals ++ "repo:octo*']}}"), .{ .headline = "StringEquals takes no wildcard", .note = "no token has exactly the value \"repo:octo*\"", .help = "Use StringLike. " ++ help });
    try expect_parts(github ++ comptime role_with(equals ++ "environment:production']}}"), .{ .headline = headline, .note = "\"environment:production\" does not say which customer", .help = "Use StringLike. " ++ help });
    try expect_parts(github ++ comptime role_with("actions = ['sts:AssumeRoleWithWebIdentity'], principals = [Principal(oidc_provider = github)]"), .{
        .headline = headline,
        .note = "no StringEquals or StringLike condition on token.actions.githubusercontent.com:sub",
        .help = "Add this condition. An operator with IfExists or ForAllValues does not count",
    });
    try expect_parts(role_with("actions = ['sts:AssumeRole'], principals = [Principal(aws = '*')]"), .{
        .headline = "The principal \"*\" is everybody on the internet, so the statement needs conditions",
        .help = "Add conditions that say who, as in {\"StringEquals\": {\"aws:PrincipalOrgID\": [\"o-example\"]}}",
    });
}

test "the policy of a bucket for everybody" {
    const start = "region = aws.region(account = production, name = 'us-east-1')\nfiles = aws.s3_bucket(name = 'files', region = region)\naws.s3_bucket_policy(bucket = files, statements = [Statement(principals = [Principal(aws = '*')], resources = ['arn:aws:s3:::files/*'], actions = ";
    const conditions = "Add conditions that say who, as in {\"IpAddress\": {\"aws:SourceIp\": [\"203.0.113.10/32\"]}}";
    try expect_parts(start ++ "['s3:PutObject'])])", .{
        .headline = "The principal \"*\" is everybody on the internet, so without conditions the statement can allow only s3:GetObject, for objects",
        .help = conditions ++ ", or allow only s3:GetObject for objects, such as arn:aws:s3:::example-files/*",
    });
    try expect_parts(start ++ "['s3:GetObject'])])", .{
        .headline = "The principal \"*\" is everybody on the internet, and the bucket files blocks public access",
        .help = conditions ++ ", or let everybody download the objects with public_access_block_configuration = PublicAccessBlockConfiguration(block_public_policy = False, restrict_public_buckets = False) in aws.s3_bucket",
    });
}

test "a trust policy with a value that no token can have" {
    const sub = "'token.actions.githubusercontent.com:sub': [";
    const like = "'StringLike': {" ++ sub ++ "'repo:octo-org/octo-repo:*']}, ";
    inline for (.{
        .{ "'StringEquals': {", "StringEquals" },
        .{ "'ForAnyValue:StringEquals': {", "StringEquals" },
        .{ "'StringEqualsIgnoreCase': {", "StringEqualsIgnoreCase" },
        // These two do not limit `sub`, so the policy needs the first condition. A token always has a `sub`.
        .{ like ++ "'ForAllValues:StringEquals': {", "StringEquals" },
        .{ like ++ "'StringEqualsIfExists': {", "StringEquals" },
    }) |case| {
        const start, const operator = case;
        try expect_parts(github_with(start ++ sub ++ "'repo:octo-org/octo-repo:ref:refs/heads/main', 'repo:octo-org/octo-repo:*']}"), .{
            .headline = operator ++ " takes no wildcard",
            .note = "no token has exactly the value \"repo:octo-org/octo-repo:*\"",
            .help = "Use StringLike for every value of this key, or a complete value without a wildcard",
        });
    }
}

test "a trust policy with a wrong statement" {
    const service = ", principal_service = 'ec2.amazonaws.com'";
    const remove = "Remove the argument. A trust policy is always for the role that has it";
    try expect_parts(role_with("actions = ['sts:AssumeRole']"), .{ .headline = "The statement needs principals or principal_service", .help = "Say who the statement is for, as in principal_service = \"ec2.amazonaws.com\"" });
    try expect_parts(role_with("actions = ['sts:AssumeRoleWithWebIdentity']"), .{ .headline = "The statement needs principals or principal_service", .help = "Say who the statement is for, as in principals = [Principal(oidc_provider = github)]" });
    try expect_parts(role_with("actions = ['sts:AssumeRoleWithSAML']"), .{ .headline = "The statement needs principals or principal_service", .help = "Say who the statement is for, as in principals = [Principal(saml_provider = okta)]" });
    try expect_parts(role_with("not_actions = ['sts:AssumeRole']" ++ service), .{ .headline = "The statement takes no not_actions, because it needs an action of sts:", .help = "Use actions, as in sts:AssumeRole" });
    try expect_parts(role_with("actions = ['sts:AssumeRole'], resources = ['*']" ++ service), .{ .headline = "The statement takes no resources", .help = remove });
    try expect_parts(role_with("actions = ['sts:AssumeRole'], not_resources = ['*']" ++ service), .{ .headline = "The statement takes no not_resources", .help = remove });
    try expect_parts(github ++ comptime role_with("actions = ['sts:AssumeRole'], principals = [Principal(oidc_provider = github)]"), .{
        .headline = "The provider needs the action sts:AssumeRoleWithWebIdentity, and cannot use sts:AssumeRole",
        .help = "Use sts:AssumeRoleWithWebIdentity in actions",
    });
    try expect_parts(role_with("actions = ['sts:AssumeRoleWithSAML'], principals = [Principal(federated = 'arn:aws:iam::333333333333:saml-provider/a')]"), .{
        .headline = "The provider is in the account 333333333333, and the role in 222222222222",
        .help = "Use a provider in the account of the role",
    });
    try expect_parts(role_with("actions = ['sts:*'], principals = [Principal(aws = '*')], conditions = {'Bool': {'aws:SecureTransport': ['true']}}"), .{
        .headline = "The principal \"*\" does not say which provider can use sts:AssumeRoleWithWebIdentity",
        .help = "Name the provider with oidc_provider, saml_provider or federated",
    });
}

test "a headline that names the parameter" {
    const volume = "aws.volume(name = 'web', region = virginia, availability_zone = 'us-east-1a', size = 1, volume_type = 'gp2', ";
    const rule = "aws.s3_bucket(name = 'files', region = virginia, versioning = 'Enabled', lifecycle_rules = [LifecycleRule(id = 'a', ";
    try expect_parts(volume ++ "throughput = 125)", .{ .headline = "Only the type gp3 takes throughput" });
    try expect_parts(volume ++ "iops = 3000)", .{ .headline = "The type gp2 takes no iops" });
    try expect_parts(rule ++ "expiration_in_days = 1, expired_object_delete_marker = True)])", .{ .headline = "S3 does not take expired_object_delete_marker together with expiration_in_days" });
    try expect_parts(rule ++ "tag_filters = {'a': 'b'}, expired_object_delete_marker = True)])", .{ .headline = "S3 does not take tag_filters together with expired_object_delete_marker" });
    try expect_parts("aws.iam_role(name = 'web', account = production, assume_role_policy = [Statement(actions = ['sts:AssumeRole'], principal_service = 'ec2.amazonaws.com')], managed_policy_arns = ['arn:aws:iam::aws:policy/A'] * 2)", .{ .headline = "The list has this value twice" });
}

test "a headline has a subject" {
    try expect_parts("aws.vpc_endpoint(name = 'x', vpc = vpc, vpc_endpoint_type = 'Interface', service_name = 'com.amazonaws.us-east-1.ec2', security_groups = [group], route_tables = [routes])", .{ .headline = "Only a gateway endpoint has route_tables" });
    try expect_parts("b = aws.subnet(name = 'b', vpc = vpc, cidr_block = '10.0.1.0/24', availability_zone = 'us-east-1a')\naws.db_subnet_group(name = 'x', description = 'x', subnets = [subnet, b])", .{ .headline = "The subnets are all in us-east-1a, and AWS needs two availability zones" });
    try expect_parts("aws.volume(name = 'x', region = virginia, availability_zone = 'us-east-1a', size = 0)", .{ .headline = "size 0 is not between 1 and 65536" });
    try expect_parts("aws.network_interface(name = 'x', subnet = subnet, security_groups = [other_group])", .{ .headline = "security_groups[0] is in the VPC b, and not in a" });
    try expect_parts("far = aws.vpc(name = 'a', region = ireland, cidr_block = '10.0.0.0/16')\naws.network_interface(name = 'x', subnet = subnet, security_groups = [aws.security_group(name = 'x', vpc = far, description = 'x', ingress = [], egress = [])])", .{ .headline = "security_groups[0] is in another VPC with the name a" });
    try expect_parts("aws.network_interface(name = 'x', subnet = subnet, security_groups = [])", .{ .headline = "A network interface needs a security group" });
    try expect_parts("[aws.network_interface_attachment(network_interface = aws.network_interface(name = n, subnet = subnet, security_groups = [group]), instance = instance, device_index = 1) for n in ['b', 'c']]", .{ .headline = "The instance a has the network interface b at device_index 1 already" });
    const attach = "[aws.volume_attachment(volume = v, instance = instance, device = d) for v, d in [(volume, '/dev/sdf'), (aws.volume(name = 'c', region = virginia, availability_zone = 'us-east-1a', size = 1), '";
    try expect_parts(attach ++ "/dev/sdf')]]", .{ .headline = "The instance a has the volume a at /dev/sdf already" });
    try expect_parts(attach ++ "/dev/xvdf')]]", .{ .headline = "The instance a has the volume a at /dev/sdf already", .note = "this is the same device as /dev/sdf" });
    try expect_parts("aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = far_gateway)", .{ .headline = "internet_gateway is in another account or region" });
}

test "the words of alondra" {
    try expect_parts("aws.security_group(name = 'x', vpc = vpc, description = 'x', egress = [], ingress = ['tcp'])", .{ .headline = "An element has the wrong type", .note = "got str, want Ingress" });
    try expect_parts("def f() -> str:\n    return 1", .{ .headline = "The result of f has the wrong type", .note = "got int, want str" });
    try expect_parts("x = 1 // 0", .{ .headline = "Floored division by zero" });
    try expect_parts("aws.vpc(name = 'x', region = virginia, cidr_block = '10.0.0.0/16', tags = {'a': 1})", .{ .headline = "A value has the wrong type", .note = "got int, want str" });
    try expect_parts("x = {'a': 'b'}['foo: got it']", .{ .headline = "Key \"foo: got it\" not in dict" });
    try expect_parts("load('b.star', '')", .{ .headline = "empty identifier" });
    // A name of the file keeps its case.
    try expect_parts("def name(a: int):\n    pass", .{ .headline = "name needs the type of its result, such as -> None" });
}

test "a fact beside the value is a note, and no help" {
    const role = comptime role_with("actions = ['sts:AssumeRole'], principal_service = 'ec2.amazonaws.com'");
    try expect_parts(role ++ "\n" ++ role, .{ .headline = "The aws.iam_role at a.star:22:13 has the same name", .note = "AWS ignores case" });
    try expect_parts("aws.s3_bucket(name = 'files', region = virginia, lifecycle_rules = [LifecycleRule(id = 'a', transitions = [Transition(storage_class = 'GLACIER_IR', transition_in_days = 4), Transition(storage_class = 'DEEP_ARCHIVE', transition_in_days = 93)])])", .{
        .headline = "transition_in_days 93 is too early",
        .note = "the rule moves the objects to GLACIER_IR after 4 days",
        .help = "Move them to DEEP_ARCHIVE after 94 days or more",
    });
}

test "a name with the end of a sentence in it" {
    try expect_parts("a = aws.vpc(name = 'Acme Inc. Prod', region = virginia, cidr_block = '10.2.0.0/16')\naws.subnet(name = 'x', vpc = a, cidr_block = '10.1.0.0/24', availability_zone = 'us-east-1a')", .{ .headline = "10.1.0.0/24 is outside 10.2.0.0/16, the block of the VPC Acme Inc. Prod" });
}

test "the second sentence of a rule is the help" {
    try expect_parts("coreweave.workload_federation_oidc_config(name = 'a', issuer_url = 'http://a.example.com', audience = 'b')", .{
        .headline = "\"http://a.example.com\" is not a URL such as https://token.actions.githubusercontent.com, with 1024 characters or fewer",
        .help = "Only an issuer on this computer can have http://",
    });
}

test "the help for user data" {
    try expect_parts("aws.launch_template(name = 'web', region = virginia, image_id = 'ami-0123456789abcdef0', instance_type = 't3.micro', security_groups = [group], user_data = '# cloud-config')", .{
        .headline = "The first line has white space after the \"#\", so cloud-init ignores the whole text",
        .help = "Write \"#cloud-config\"",
    });
}

test "the name of an argument keeps its case" {
    const entry = "aws.network_acl_entry(network_acl = aws.network_acl(name = 'a', vpc = vpc), rule_number = 1, protocol = '-1', rule_action = 'deny', cidr_block = '10.0.0.0/8', from_port = 5)";
    try expect_parts(entry, .{ .headline = "protocol = \"-1\" takes no ports" });
}

test "a key with a dot, and one that leaves no room for the reason" {
    try expect_parts("cloud_config(yum_repos = {'my.repo': {}})", .{ .headline = "my.repo needs one of these keys: baseurl, metalink, mirrorlist" });
    const key = "k" ** 1000;
    try expect_parts("cloud_config(yum_repos = {'" ++ key ++ "': {'baseurl': 'https://a', 'password': 'b'}})", .{ .headline = ("cloud_config: for parameter yum_repos." ++ key ++ ".password: it")[0..1024] });
}

test "a name of a provider without its module" {
    inline for (.{ .{ "coreweave_cks_cluster", "Write coreweave.cks_cluster" }, .{ "aws_vpc", "Write aws.vpc" }, .{ "aws_account", "Write aws.account" }, .{ "aws_route53_record_set", "Write aws.route53_record_set" }, .{ "redfish_virtual_media", "Write redfish.virtual_media" }, .{ "aws_lambda_function", null } }) |case| {
        try expect_parts(case[0] ++ "(name = 'a')", .{ .headline = "Undefined: " ++ case[0], .help = case[1] });
    }
}
