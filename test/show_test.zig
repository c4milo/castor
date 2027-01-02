//! What `castor show` writes for files that are right.
const std = @import("std");
const castor = @import("castor");

fn expect_output(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    configuration.run("a.star", source) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try std.testing.expectEqualStrings(expected, output.written());
}

test "the same DNS name can have two types" {
    try expect_output(
        \\production = aws.account(name = "production", id = "222222222222")
        \\zone = aws.route53_hosted_zone(name = "example.com", account = production)
        \\aws.route53_record_set(hosted_zone = zone, name = "example.com", type = "A", ttl = 60, resource_records = ["192.0.2.1"])
        \\aws.route53_record_set(hosted_zone = zone, name = "example.com", type = "TXT", ttl = 60, resource_records = ['"v=spf1 -all"'])
    ,
        \\aws.route53_hosted_zone "example.com"  # a.star:2
        \\    account = aws.account "production" (222222222222)
        \\
        \\aws.route53_record_set "example.com"  # a.star:3
        \\    hosted_zone      = aws.route53_hosted_zone "example.com"
        \\    type             = "A"
        \\    ttl              = 60
        \\    resource_records = ["192.0.2.1"]
        \\
        \\aws.route53_record_set "example.com"  # a.star:4
        \\    hosted_zone      = aws.route53_hosted_zone "example.com"
        \\    type             = "TXT"
        \\    ttl              = 60
        \\    resource_records = ["\"v=spf1 -all\""]
        \\
        \\3 resources
        \\
    );
}

test "a resource shows the values that it has" {
    try expect_output(
        \\production = aws.account(name = "production", id = "222222222222")
        \\ireland = aws.region(account = production, name = "eu-west-1")
        \\vpc = aws.vpc(name = "main", region = ireland, cidr_block = "10.0.0.0/16", tags = {"team": "web"})
        \\aws.security_group(name = "closed", vpc = vpc, description = "closed", ingress = [], egress = [Egress(self = True)])
        \\role = aws.iam_role(
        \\    name = "a",
        \\    account = production,
        \\    assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")],
        \\    policies = {"all": [Statement(actions = ["*"], resources = ["*"])]},
        \\)
    ,
        \\aws.vpc "main"  # a.star:3
        \\    region               = aws.region "eu-west-1" in aws.account "production" (222222222222)
        \\    cidr_block           = "10.0.0.0/16"
        \\    enable_dns_support   = True
        \\    enable_dns_hostnames = False
        \\    tags                 = {"team": "web"}
        \\
        \\aws.security_group "closed"  # a.star:4
        \\    vpc         = aws.vpc "main"
        \\    description = "closed"
        \\    ingress     = []
        \\    egress      = [Egress(self = True)]
        \\
        \\aws.iam_role "a"  # a.star:5
        \\    account            = aws.account "production" (222222222222)
        \\    assume_role_policy = [Statement(
        \\        effect            = "Allow",
        \\        actions           = ["sts:AssumeRole"],
        \\        principal_service = "ec2.amazonaws.com",
        \\    )]
        \\    policies           = {"all": [Statement(effect = "Allow", actions = ["*"], resources = ["*"])]}
        \\
        \\3 resources
        \\
    );
}

test "a text with a quote" {
    try expect_output(
        \\aws.iam_role(
        \\    name = "a",
        \\    account = aws.account(name = "production", id = "222222222222"),
        \\    assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")],
        \\    policies = {"all": [Statement(actions = ["*"], resources = ["arn:aws:s3:::a\"b\"/*"])]},
        \\)
    ,
        \\aws.iam_role "a"  # a.star:1
        \\    account            = aws.account "production" (222222222222)
        \\    assume_role_policy = [Statement(
        \\        effect            = "Allow",
        \\        actions           = ["sts:AssumeRole"],
        \\        principal_service = "ec2.amazonaws.com",
        \\    )]
        \\    policies           = {
        \\        "all": [Statement(
        \\            effect    = "Allow",
        \\            actions   = ["*"],
        \\            resources = ["arn:aws:s3:::a\"b\"/*"],
        \\        )],
        \\    }
        \\
        \\1 resource
        \\
    );
}

test "a value takes more lines when its line has more than 100 columns" {
    try expect_output(
        \\production = aws.account(name = "production", id = "222222222222")
        \\zone = aws.route53_hosted_zone(name = "example.com", account = production)
        \\addresses = ["192.0.2.100", "192.0.2.101", "192.0.2.102", "192.0.2.103"]
        \\aws.route53_record_set(hosted_zone = zone, name = "a.example.com", type = "A", ttl = 60, resource_records = addresses + ["192.100.2.104"])
        \\aws.route53_record_set(hosted_zone = zone, name = "b.example.com", type = "A", ttl = 60, resource_records = addresses + ["192.100.20.104"])
    ,
        \\aws.route53_hosted_zone "example.com"  # a.star:2
        \\    account = aws.account "production" (222222222222)
        \\
        \\aws.route53_record_set "a.example.com"  # a.star:4
        \\    hosted_zone      = aws.route53_hosted_zone "example.com"
        \\    type             = "A"
        \\    ttl              = 60
        \\    resource_records = ["192.0.2.100", "192.0.2.101", "192.0.2.102", "192.0.2.103", "192.100.2.104"]
        \\
        \\aws.route53_record_set "b.example.com"  # a.star:5
        \\    hosted_zone      = aws.route53_hosted_zone "example.com"
        \\    type             = "A"
        \\    ttl              = 60
        \\    resource_records = [
        \\        "192.0.2.100",
        \\        "192.0.2.101",
        \\        "192.0.2.102",
        \\        "192.0.2.103",
        \\        "192.100.20.104",
        \\    ]
        \\
        \\3 resources
        \\
    );
}

test "the comma after a part of a value counts" {
    // The line of `resources` has 100 columns with its comma in the first policy, and would have 101 in the second one.
    try expect_output(
        \\production = aws.account(name = "production", id = "222222222222")
        \\buckets = ["arn:aws:s3:::xxxxxxxxxxxxxxxxxxxxx", "arn:aws:s3:::yyyyyyyyyyyyyyyyyyyyyyyy"]
        \\longer = [buckets[0], buckets[1] + "y"]
        \\aws.iam_managed_policy(name = "a", account = production, statements = [Statement(actions = ["s3:GetObject"], resources = buckets)])
        \\aws.iam_managed_policy(name = "b", account = production, statements = [Statement(actions = ["s3:GetObject"], resources = longer)])
    ,
        \\aws.iam_managed_policy "a"  # a.star:4
        \\    account    = aws.account "production" (222222222222)
        \\    statements = [Statement(
        \\        effect    = "Allow",
        \\        actions   = ["s3:GetObject"],
        \\        resources = ["arn:aws:s3:::xxxxxxxxxxxxxxxxxxxxx", "arn:aws:s3:::yyyyyyyyyyyyyyyyyyyyyyyy"],
        \\    )]
        \\
        \\aws.iam_managed_policy "b"  # a.star:5
        \\    account    = aws.account "production" (222222222222)
        \\    statements = [Statement(
        \\        effect    = "Allow",
        \\        actions   = ["s3:GetObject"],
        \\        resources = [
        \\            "arn:aws:s3:::xxxxxxxxxxxxxxxxxxxxx",
        \\            "arn:aws:s3:::yyyyyyyyyyyyyyyyyyyyyyyyy",
        \\        ],
        \\    )]
        \\
        \\2 resources
        \\
    );
}

test "a list of one long string stays on one line" {
    try expect_output(
        \\production = aws.account(name = "production", id = "222222222222")
        \\zone = aws.route53_hosted_zone(name = "example.com", account = production)
        \\aws.route53_record_set(hosted_zone = zone, name = "example.com", type = "TXT", ttl = 60, resource_records = ['"vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv"'])
    ,
        \\aws.route53_hosted_zone "example.com"  # a.star:2
        \\    account = aws.account "production" (222222222222)
        \\
        \\aws.route53_record_set "example.com"  # a.star:3
        \\    hosted_zone      = aws.route53_hosted_zone "example.com"
        \\    type             = "TXT"
        \\    ttl              = 60
        \\    resource_records = ["\"vvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvvv\""]
        \\
        \\2 resources
        \\
    );
}

test "a terminal gets the same words in the same columns, with colors, a vertical line and a check mark" {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    try configuration.run("a.star", "aws.route53_hosted_zone(name = 'example.com', account = aws.account(name = 'a', id = '222222222222'))");
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .escape_codes });
    try std.testing.expectEqualStrings("\x1b[1m\x1b[35maws.route53_hosted_zone\x1b[0m \x1b[1m\"example.com\"\x1b[0m  \x1b[2m# a.star:1\x1b[0m\n" ++
        "\x1b[2m│\x1b[0m   account\x1b[2m = \x1b[0m\x1b[35maws.account\x1b[0m \"a\"\x1b[2m (222222222222)\x1b[0m\n" ++
        "\n\x1b[32m✓ \x1b[0m\x1b[1m1\x1b[0m resource\n", output.written());
}

test "a reference says its place when its name is not the only one" {
    try expect_output(
        \\account = aws.account(name = "a\" (111111111111)", id = "222222222222")
        \\regions = [aws.region(account = account, name = name) for name in ["eu-west-1", "us-east-1"]]
        \\vpcs = [aws.vpc(name = "main", region = region, cidr_block = "10.0.0.0/16") for region in regions]
        \\aws.route_table(name = "main", vpc = vpcs[1])
    ,
        \\aws.vpc "main"  # a.star:3
        \\    region               = aws.region "eu-west-1" in aws.account "a\" (111111111111)" (222222222222)
        \\    cidr_block           = "10.0.0.0/16"
        \\    enable_dns_support   = True
        \\    enable_dns_hostnames = False
        \\
        \\aws.vpc "main"  # a.star:3
        \\    region               = aws.region "us-east-1" in aws.account "a\" (111111111111)" (222222222222)
        \\    cidr_block           = "10.0.0.0/16"
        \\    enable_dns_support   = True
        \\    enable_dns_hostnames = False
        \\
        \\aws.route_table "main"  # a.star:4
        \\    vpc = aws.vpc "main" in aws.region "us-east-1" in aws.account "a\" (111111111111)" (222222222222)
        \\
        \\3 resources
        \\
    );
}

test "each reference to a repeated name says its place, and reset clears the repeated names" {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const source =
        \\account = aws.account(name = "a", id = "222222222222")
        \\regions = [aws.region(account = account, name = name) for name in names]
        \\vpcs = [aws.vpc(name = "main", region = region, cidr_block = "10.0.0.0/16") for region in regions]
        \\other = aws.vpc(name = "other", region = regions[0], cidr_block = "10.1.0.0/16")
        \\[aws.route_table(name = str(index), vpc = vpc) for index, vpc in enumerate(vpcs + [other])]
    ;
    try configuration.run("a.star", "names = ['eu-west-1', 'us-east-1', 'us-west-2']\n" ++ source);
    try expect_vpc_lines(&configuration, &.{
        "aws.vpc \"main\" in aws.region \"eu-west-1\" in",
        "aws.vpc \"main\" in aws.region \"us-east-1\" in",
        "aws.vpc \"main\" in aws.region \"us-west-2\" in",
        "aws.vpc \"other\"\n",
    });
    configuration.reset();
    try configuration.run("a.star", "names = ['eu-west-1']\n" ++ source);
    try expect_vpc_lines(&configuration, &.{ "aws.vpc \"main\"\n", "aws.vpc \"other\"\n" });
}

/// Checks how the text after each `vpc = ` starts.
fn expect_vpc_lines(configuration: *const castor.Configuration, expected: []const []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    try castor.show(configuration, .{ .writer = &output.writer, .mode = .no_color });
    var parts = std.mem.splitSequence(u8, output.written(), "    vpc = ");
    _ = parts.first();
    for (expected) |line| try std.testing.expectStringStartsWith(parts.next().?, line);
    try std.testing.expectEqual(null, parts.next());
}

test "a reference to a resource of CoreWeave says its zone when its name is not the only one" {
    try expect_output(
        \\vpcs = [coreweave.networking_vpc(name = "main", zone = zone, disable_public_services = True, disable_public_access = False, vpc_prefixes = [VpcPrefix(name = str(i), value = "10." + str(i) + ".0.0/16") for i in range(3)]) for zone in ["US-EAST-04A", "US-WEST-01A"]]
        \\coreweave.cks_cluster(name = "main", zone = "US-WEST-01A", vpc = vpcs[1], version = "v1.38", pod_cidr_name = "0", service_cidr_name = "1", internal_lb_cidr_names = ["2"], node_port_range = NodePortRange(start = 30000, end = 32767))
    ,
        \\coreweave.networking_vpc "main"  # a.star:1
        \\    zone                    = "US-EAST-04A"
        \\    disable_public_services = True
        \\    disable_public_access   = False
        \\    vpc_prefixes            = [
        \\        VpcPrefix(name = "0", value = "10.0.0.0/16"),
        \\        VpcPrefix(name = "1", value = "10.1.0.0/16"),
        \\        VpcPrefix(name = "2", value = "10.2.0.0/16"),
        \\    ]
        \\
        \\coreweave.networking_vpc "main"  # a.star:1
        \\    zone                    = "US-WEST-01A"
        \\    disable_public_services = True
        \\    disable_public_access   = False
        \\    vpc_prefixes            = [
        \\        VpcPrefix(name = "0", value = "10.0.0.0/16"),
        \\        VpcPrefix(name = "1", value = "10.1.0.0/16"),
        \\        VpcPrefix(name = "2", value = "10.2.0.0/16"),
        \\    ]
        \\
        \\coreweave.cks_cluster "main"  # a.star:2
        \\    zone                   = "US-WEST-01A"
        \\    vpc                    = coreweave.networking_vpc "main" in "US-WEST-01A"
        \\    version                = "v1.38"
        \\    pod_cidr_name          = "0"
        \\    service_cidr_name      = "1"
        \\    internal_lb_cidr_names = ["2"]
        \\    public                 = False
        \\    node_port_range        = NodePortRange(start = 30000, end = 32767)
        \\
        \\3 resources
        \\
    );
}

test "a resource of a whole organization has no zone, and its title can be an ID" {
    try expect_output(
        \\ci = coreweave.iam_service_account(id = "ci", organization_id = "a1b2c3")
        \\coreweave.iam_access_policy(access_policy_id = "readers", organization_id = "a1b2c3", rules = [IamAccessPolicyRule(actions = ["read_auth"], service_accounts = [ci])])
        \\gateway = coreweave.inference_gateway(name = "chat", zones = ["US-EAST-04A"], auth = InferenceGatewayAuth(coreweave = InferenceCoreweaveAuth()), routing = InferenceGatewayRouting(path_based = InferencePathBasedRouting()))
        \\images = coreweave.container_registry_namespace(name = "images", zone = "US-EAST-04A")
        \\coreweave.container_registry_access_configuration(namespace = images, policy_sets = {})
    ,
        \\coreweave.iam_service_account "ci"  # a.star:1
        \\    organization_id = "a1b2c3"
        \\
        \\coreweave.iam_access_policy "readers"  # a.star:2
        \\    organization_id = "a1b2c3"
        \\    description     = ""
        \\    rules           = [IamAccessPolicyRule(
        \\        actions          = ["read_auth"],
        \\        service_accounts = [coreweave.iam_service_account "ci"],
        \\    )]
        \\
        \\coreweave.inference_gateway "chat"  # a.star:3
        \\    zones   = ["US-EAST-04A"]
        \\    auth    = InferenceGatewayAuth(coreweave = InferenceCoreweaveAuth())
        \\    routing = InferenceGatewayRouting(path_based = InferencePathBasedRouting())
        \\
        \\coreweave.container_registry_namespace "images"  # a.star:4
        \\    zone = "US-EAST-04A"
        \\
        \\coreweave.container_registry_access_configuration  # a.star:5
        \\    namespace   = coreweave.container_registry_namespace "images"
        \\    policy_sets = {}
        \\
        \\5 resources
        \\
    );
}

/// A listener and its rule. A listener has no name.
const rule_source =
    \\virginia = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "us-east-1")
    \\vpc = aws.vpc(name = "a", region = virginia, cidr_block = "10.0.0.0/16")
    \\subnets = [aws.subnet(name = zone, vpc = vpc, cidr_block = block, availability_zone = zone) for zone, block in [("us-east-1a", "10.0.0.0/24"), ("us-east-1b", "10.0.1.0/24")]]
    \\group = aws.security_group(name = "a", vpc = vpc, description = "a", ingress = [], egress = [])
    \\web = aws.load_balancer(name = "web", type = "application", scheme = "internal", subnet_mappings = [SubnetMapping(subnet = subnet) for subnet in subnets], security_groups = [group])
    \\listener = aws.listener(load_balancer = web, port = 80, protocol = "HTTP", fixed_response_config = FixedResponseConfig(status_code = "404"))
    \\aws.listener_rule(listener = listener, priority = 1, conditions = [RuleCondition(field = "path-pattern", values = ["/old/*"])], redirect_config = RedirectConfig(status_code = "HTTP_301", path = "/new"))
;

test "a reference to a resource without a name has what identifies it" {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    try configuration.run("a.star", rule_source);
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try std.testing.expectStringEndsWith(output.written(),
        \\aws.listener_rule  # a.star:7
        \\    listener        = aws.listener(load_balancer = aws.load_balancer "web", port = 80)
        \\    priority        = 1
        \\    conditions      = [RuleCondition(field = "path-pattern", values = ["/old/*"])]
        \\    redirect_config = RedirectConfig(status_code = "HTTP_301", path = "/new")
        \\
        \\7 resources
        \\
    );
    output.clearRetainingCapacity();
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "" }).show_all(&configuration);
    try std.testing.expect(std.mem.find(u8, output.written(),
        \\"arguments":{"listener":{"ref":"aws.listener","name":null,"account":"222222222222","region":"us-east-1","load_balancer":{"ref":"aws.load_balancer","name":"web","account":"222222222222","region":"us-east-1"},"port":80},"priority":1,
    ) != null);
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
    _ = @import("failure_report_test.zig");
    _ = @import("headline_test.zig");
    _ = @import("json_show_test.zig");
    _ = @import("mask_test.zig");
}
