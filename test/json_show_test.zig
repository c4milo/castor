//! What `castor show --json` writes for files that are right, and for files with mistakes.
const std = @import("std");
const castor = @import("castor");

fn expect_lines(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "infra" };
    if (configuration.run("a.star", source)) |_| try json.show_all(&configuration) else |_| try show_failure(json, &configuration, source);
    try std.testing.expectEqualStrings(expected, output.written());
}

fn show_failure(json: castor.JsonShow, configuration: *const castor.Configuration, source: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{source}, .mistake = configuration.mistake() };
    try json.show_failure(report, arena.allocator());
}

test "a reference always says its account and its region" {
    try expect_lines(
        \\production = aws.account(name = "production", id = "222222222222")
        \\ireland = aws.region(account = production, name = "eu-west-1")
        \\vpc = aws.vpc(name = "web", region = ireland, cidr_block = "10.0.0.0/16", tags = {"team": "é"})
        \\aws.security_group(name = "closed", vpc = vpc, description = "closed", ingress = [], egress = [Egress(self = True)])
    ,
        \\{"type":"resource","function":"aws.vpc","name":"web","file":"infra/a.star","line":3,"column":14,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws.region","name":"eu-west-1","account":"222222222222"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false,"tags":{"team":"\u00e9"}}}
        \\{"type":"resource","function":"aws.security_group","name":"closed","file":"infra/a.star","line":4,"column":19,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"vpc":{"ref":"aws.vpc","name":"web","account":"222222222222","region":"eu-west-1"},"description":"closed","ingress":[],"egress":[{"self":true}]}}
        \\{"type":"summary","resources":2,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "a resource without a region, and one without a name" {
    try expect_lines(
        \\production = aws.account(name = "production", id = "222222222222")
        \\trust = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")]
        \\aws.iam_role(name = "a", account = production, assume_role_policy = trust)
        \\vpc = aws.vpc(name = "web", region = aws.region(account = production, name = "eu-west-1"), cidr_block = "10.0.0.0/16")
        \\aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = aws.internet_gateway(name = "web", region = aws.region(account = production, name = "eu-west-1")))
    ,
        \\{"type":"resource","function":"aws.iam_role","name":"a","file":"infra/a.star","line":3,"column":13,"provider":"aws","account":"222222222222","arguments":{"account":{"ref":"aws.account","name":"production","id":"222222222222"},"assume_role_policy":[{"effect":"Allow","actions":["sts:AssumeRole"],"principal_service":"ec2.amazonaws.com"}]}}
        \\{"type":"resource","function":"aws.vpc","name":"web","file":"infra/a.star","line":4,"column":14,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws.region","name":"eu-west-1","account":"222222222222"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false}}
        \\{"type":"resource","function":"aws.internet_gateway","name":"web","file":"infra/a.star","line":5,"column":78,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws.region","name":"eu-west-1","account":"222222222222"}}}
        \\{"type":"resource","function":"aws.vpc_gateway_attachment","name":null,"file":"infra/a.star","line":5,"column":27,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"vpc":{"ref":"aws.vpc","name":"web","account":"222222222222","region":"eu-west-1"},"internet_gateway":{"ref":"aws.internet_gateway","name":"web","account":"222222222222","region":"eu-west-1"}}}
        \\{"type":"summary","resources":4,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "the principals and the conditions of a statement" {
    try expect_lines(
        \\production = aws.account(name = "production", id = "222222222222")
        \\github = aws.iam_oidc_provider(name = "github", account = production, url = "https://token.actions.githubusercontent.com")
        \\files = aws.s3_bucket(name = "files", region = aws.region(account = production, name = "eu-west-1"))
        \\aws.s3_bucket_policy(bucket = files, statements = [Statement(principals = [Principal(account = production), Principal(aws = "*")], actions = ["s3:*"], resources = ["arn:aws:s3:::files"], conditions = {"Bool": {"aws:SecureTransport": ["true"]}})])
    ,
        \\{"type":"resource","function":"aws.iam_oidc_provider","name":"github","file":"infra/a.star","line":2,"column":31,"provider":"aws","account":"222222222222","arguments":{"account":{"ref":"aws.account","name":"production","id":"222222222222"},"url":"https://token.actions.githubusercontent.com"}}
        \\{"type":"resource","function":"aws.s3_bucket","name":"files","file":"infra/a.star","line":3,"column":22,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws.region","name":"eu-west-1","account":"222222222222"}}}
        \\{"type":"resource","function":"aws.s3_bucket_policy","name":null,"file":"infra/a.star","line":4,"column":21,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"bucket":{"ref":"aws.s3_bucket","name":"files","account":"222222222222","region":"eu-west-1"},"statements":[{"effect":"Allow","actions":["s3:*"],"resources":["arn:aws:s3:::files"],"principals":[{"account":{"ref":"aws.account","name":"production","id":"222222222222"}},{"aws":"*"}],"conditions":{"Bool":{"aws:SecureTransport":["true"]}}}]}}
        \\{"type":"summary","resources":3,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "a resource of CoreWeave, and a reference to it, say their zone" {
    try expect_lines(
        \\files = coreweave.object_storage_bucket(name = "files", zone = "US-EAST-04A")
        \\coreweave.object_storage_bucket_versioning(bucket = files, status = "Enabled")
    ,
        \\{"type":"resource","function":"coreweave.object_storage_bucket","name":"files","file":"infra/a.star","line":1,"column":40,"provider":"coreweave","zone":"US-EAST-04A","arguments":{"zone":"US-EAST-04A"}}
        \\{"type":"resource","function":"coreweave.object_storage_bucket_versioning","name":null,"file":"infra/a.star","line":2,"column":43,"provider":"coreweave","zone":"US-EAST-04A","arguments":{"bucket":{"ref":"coreweave.object_storage_bucket","name":"files","zone":"US-EAST-04A"},"status":"Enabled"}}
        \\{"type":"summary","resources":2,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "flow logs with one name in two regions, and each one says its region" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var configuration: castor.Configuration = undefined;
    try configuration.init(std.testing.allocator, .{ .needs_project = false });
    defer configuration.deinit(std.testing.allocator);
    try configuration.run("a.star",
        \\account = aws.account(name = "production", id = "222222222222")
        \\for_region = {name: aws.region(account = account, name = name) for name in ["us-east-1", "eu-west-1"]}
        \\vpcs = [aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16") for region in for_region.values()]
        \\logs = aws.s3_bucket(name = "logs", region = for_region["us-east-1"])
        \\[aws.flow_log(name = "web", vpc = vpc, traffic_type = "ALL", log_destination = logs) for vpc in vpcs]
    );
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_all(&configuration);
    inline for (.{ "us-east-1", "eu-west-1" }) |region| {
        const start = "\"function\":\"aws.flow_log\",\"name\":\"web\",\"file\":\"a.star\",\"line\":5,\"column\":14,\"provider\":\"aws\",\"account\":\"222222222222\",\"region\":\"" ++ region ++ "\"";
        try std.testing.expect(std.mem.find(u8, output.written(), start) != null);
    }
}

test "a resource of a whole organization has no zone, and its name can be an ID" {
    try expect_lines(
        \\ci = coreweave.iam_service_account(id = "ci", organization_id = "a1b2c3")
        \\idp = coreweave.workload_federation_oidc_config(name = "idp", issuer_url = "https://issuer.example.com", audience = "a")
        \\coreweave.iam_service_account_oidc_trust_config(id = "main", service_account = ci, workload_federation_oidc_config = idp, cel = "true")
    ,
        \\{"type":"resource","function":"coreweave.iam_service_account","name":"ci","file":"infra/a.star","line":1,"column":35,"provider":"coreweave","arguments":{"organization_id":"a1b2c3"}}
        \\{"type":"resource","function":"coreweave.workload_federation_oidc_config","name":"idp","file":"infra/a.star","line":2,"column":48,"provider":"coreweave","arguments":{"issuer_url":"https://issuer.example.com","audience":"a"}}
        \\{"type":"resource","function":"coreweave.iam_service_account_oidc_trust_config","name":"main","file":"infra/a.star","line":3,"column":48,"provider":"coreweave","arguments":{"service_account":{"ref":"coreweave.iam_service_account","name":"ci"},"workload_federation_oidc_config":{"ref":"coreweave.workload_federation_oidc_config","name":"idp"},"cel":"true"}}
        \\{"type":"summary","resources":3,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "each type error has a line, and no summary follows" {
    try expect_lines("a = aws.vpc(name = 1)",
        \\{"type":"error","kind":"type","message":"aws.vpc: missing argument for region","file":"infra/a.star","line":1,"column":9,"headline":"Missing argument for region","function":"aws.vpc"}
        \\{"type":"error","kind":"type","message":"aws.vpc: missing argument for cidr_block","file":"infra/a.star","line":1,"column":9,"headline":"Missing argument for cidr_block","function":"aws.vpc"}
        \\{"type":"error","kind":"type","message":"aws.vpc: for parameter name: got int, want str","file":"infra/a.star","line":1,"column":20,"headline":"name has the wrong type","function":"aws.vpc","parameter":"name","note":"got int, want str"}
        \\
    );
    try expect_lines("x = = 1",
        \\{"type":"error","kind":"syntax","message":"got '=', want primary expression","file":"infra/a.star","line":1,"column":5,"headline":"Got '=', want primary expression"}
        \\
    );
}

test "a value that a check refuses has its own place, and the call has another" {
    try expect_lines(
        \\production = aws.account(name = "production", id = "222222222222")
        \\ireland = aws.region(account = production, name = "eu-west-1")
        \\aws.vpc(name = "web", region = ireland, cidr_block = "10.0.0.0/16", enable_dns_support = False, enable_dns_hostnames = True)
    ,
        \\{"type":"error","kind":"evaluation","message":"aws.vpc: for parameter enable_dns_hostnames: it needs enable_dns_support","file":"infra/a.star","line":3,"column":120,"headline":"enable_dns_hostnames needs enable_dns_support","function":"aws.vpc","parameter":"enable_dns_hostnames","calls":[{"function":"<toplevel>","file":"infra/a.star","line":3,"column":8}]}
        \\
    );
}

test "a mistake inside a function has the calls that led to it" {
    try expect_lines(
        \\def inner() -> None:
        \\    fail("no")
        \\
        \\inner()
    ,
        \\{"type":"error","kind":"evaluation","message":"fail: no","file":"infra/a.star","line":2,"column":5,"headline":"no","calls":[{"function":"inner","file":"infra/a.star","line":2,"column":9},{"function":"<toplevel>","file":"infra/a.star","line":4,"column":6}]}
        \\
    );
}

test "a mistake outside of a function has one call" {
    try expect_lines("fail(\"no\")",
        \\{"type":"error","kind":"evaluation","message":"fail: no","file":"infra/a.star","line":1,"column":1,"headline":"no","calls":[{"function":"<toplevel>","file":"infra/a.star","line":1,"column":5}]}
        \\
    );
}

test "a message that ends inside a character is a string" {
    // alondra cuts a message after 1024 bytes, which is here in the middle of the last one.
    const text = "a" ++ "\\u00e9" ** 508 ++ "\\ufffd";
    try expect_lines("fail(\"a" ++ "é" ** 700 ++ "\")", "{\"type\":\"error\",\"kind\":\"evaluation\",\"message\":\"fail: " ++ text ++
        "\",\"file\":\"infra/a.star\",\"line\":1,\"column\":1,\"headline\":\"" ++ text ++ "\",\"calls\":[{\"function\":\"<toplevel>\",\"file\":\"infra/a.star\",\"line\":1,\"column\":5}]}\n");
}

test "an argument that is not UTF-8 keeps its bytes" {
    try expect_lines(
        \\region = aws.region(account = aws.account(name = "production", id = "222222222222"), name = "eu-west-1")
        \\vpc = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\group = aws.security_group(name = "web", vpc = vpc, description = "web", ingress = [], egress = [])
        \\aws.launch_template(name = "web", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = "é"[1:])
    ,
        \\{"type":"resource","function":"aws.vpc","name":"web","file":"infra/a.star","line":2,"column":14,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws.region","name":"eu-west-1","account":"222222222222"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false}}
        \\{"type":"resource","function":"aws.security_group","name":"web","file":"infra/a.star","line":3,"column":27,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"vpc":{"ref":"aws.vpc","name":"web","account":"222222222222","region":"eu-west-1"},"description":"web","ingress":[],"egress":[]}}
        \\{"type":"resource","function":"aws.launch_template","name":"web","file":"infra/a.star","line":4,"column":20,"provider":"aws","account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws.region","name":"eu-west-1","account":"222222222222"},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.large","security_groups":[{"ref":"aws.security_group","name":"web","account":"222222222222","region":"eu-west-1"}],"user_data":{"base64":"qQ=="}}}
        \\{"type":"summary","resources":3,"images":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "a line says how many type errors castor left out" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var configuration: castor.Configuration = undefined;
    try configuration.init(std.testing.allocator, .{ .needs_project = false });
    defer configuration.deinit(std.testing.allocator);
    const source = "aws.vpc()\n" ** 100;
    try std.testing.expectError(error.Failed, configuration.run("a.star", source));
    const failure = &configuration.evaluator.failure;
    try std.testing.expect(failure.type_errors_omitted > 0);
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try show_failure(json, &configuration, source);
    var buffer: [64]u8 = undefined;
    const last = try std.fmt.bufPrint(&buffer, "\n{{\"type\":\"omitted\",\"errors\":{d}}}\n", .{failure.type_errors_omitted});
    try std.testing.expect(std.mem.endsWith(u8, output.written(), last));
    try std.testing.expectEqual(failure.type_errors.len + 1, std.mem.countScalar(u8, output.written(), '\n'));
}
