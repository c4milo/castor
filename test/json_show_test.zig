//! What `castor show --json` writes for files that are right, and for files with mistakes.
const std = @import("std");
const castor = @import("castor");

fn expect_lines(source: []const u8, expected: []const u8) !void {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{});
    defer configuration.deinit(gpa);
    var output: std.Io.Writer.Allocating = .init(gpa);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "infra" };
    if (configuration.run("a.star", source)) |_| try json.show_all(&configuration) else |_| try json.show_failure(&configuration.evaluator.failure, null);
    try std.testing.expectEqualStrings(expected, output.written());
}

test "a reference always says its account and its region" {
    try expect_lines(
        \\production = aws_account(name = "production", id = "222222222222")
        \\ireland = aws_region(account = production, name = "eu-west-1")
        \\vpc = aws_vpc(name = "web", region = ireland, cidr_block = "10.0.0.0/16", tags = {"team": "é"})
        \\aws_security_group(name = "closed", vpc = vpc, description = "closed", ingress = [], egress = [Egress(self = True)])
    ,
        \\{"type":"resource","function":"aws_vpc","name":"web","file":"infra/a.star","line":3,"column":14,"account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws_region","name":"eu-west-1","account":"222222222222"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false,"tags":{"team":"\u00e9"}}}
        \\{"type":"resource","function":"aws_security_group","name":"closed","file":"infra/a.star","line":4,"column":19,"account":"222222222222","region":"eu-west-1","arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"222222222222","region":"eu-west-1"},"description":"closed","ingress":[],"egress":[{"self":true}]}}
        \\{"type":"summary","resources":2,"images":0}
        \\
    );
}

test "a resource without a region, and one without a name" {
    try expect_lines(
        \\production = aws_account(name = "production", id = "222222222222")
        \\trust = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")]
        \\aws_iam_role(name = "a", account = production, assume_role_policy = trust)
        \\vpc = aws_vpc(name = "web", region = aws_region(account = production, name = "eu-west-1"), cidr_block = "10.0.0.0/16")
        \\aws_vpc_gateway_attachment(vpc = vpc, internet_gateway = aws_internet_gateway(name = "web", region = aws_region(account = production, name = "eu-west-1")))
    ,
        \\{"type":"resource","function":"aws_iam_role","name":"a","file":"infra/a.star","line":3,"column":13,"account":"222222222222","arguments":{"account":{"ref":"aws_account","name":"production","id":"222222222222"},"assume_role_policy":[{"effect":"Allow","actions":["sts:AssumeRole"],"principal_service":"ec2.amazonaws.com"}]}}
        \\{"type":"resource","function":"aws_vpc","name":"web","file":"infra/a.star","line":4,"column":14,"account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws_region","name":"eu-west-1","account":"222222222222"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false}}
        \\{"type":"resource","function":"aws_internet_gateway","name":"web","file":"infra/a.star","line":5,"column":78,"account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws_region","name":"eu-west-1","account":"222222222222"}}}
        \\{"type":"resource","function":"aws_vpc_gateway_attachment","name":null,"file":"infra/a.star","line":5,"column":27,"account":"222222222222","region":"eu-west-1","arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"222222222222","region":"eu-west-1"},"internet_gateway":{"ref":"aws_internet_gateway","name":"web","account":"222222222222","region":"eu-west-1"}}}
        \\{"type":"summary","resources":4,"images":0}
        \\
    );
}

test "the principals and the conditions of a statement" {
    try expect_lines(
        \\production = aws_account(name = "production", id = "222222222222")
        \\github = aws_iam_oidc_provider(name = "github", account = production, url = "https://token.actions.githubusercontent.com")
        \\files = aws_s3_bucket(name = "files", region = aws_region(account = production, name = "eu-west-1"))
        \\aws_s3_bucket_policy(bucket = files, statements = [Statement(principals = [Principal(account = production), Principal(aws = "*")], actions = ["s3:*"], resources = ["arn:aws:s3:::files"], conditions = {"Bool": {"aws:SecureTransport": ["true"]}})])
    ,
        \\{"type":"resource","function":"aws_iam_oidc_provider","name":"github","file":"infra/a.star","line":2,"column":31,"account":"222222222222","arguments":{"account":{"ref":"aws_account","name":"production","id":"222222222222"},"url":"https://token.actions.githubusercontent.com"}}
        \\{"type":"resource","function":"aws_s3_bucket","name":"files","file":"infra/a.star","line":3,"column":22,"account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws_region","name":"eu-west-1","account":"222222222222"}}}
        \\{"type":"resource","function":"aws_s3_bucket_policy","name":null,"file":"infra/a.star","line":4,"column":21,"account":"222222222222","region":"eu-west-1","arguments":{"bucket":{"ref":"aws_s3_bucket","name":"files","account":"222222222222","region":"eu-west-1"},"statements":[{"effect":"Allow","actions":["s3:*"],"resources":["arn:aws:s3:::files"],"principals":[{"account":{"ref":"aws_account","name":"production","id":"222222222222"}},{"aws":"*"}],"conditions":{"Bool":{"aws:SecureTransport":["true"]}}}]}}
        \\{"type":"summary","resources":3,"images":0}
        \\
    );
}

test "a resource of CoreWeave, and a reference to it, say their zone" {
    try expect_lines(
        \\files = coreweave_object_storage_bucket(name = "files", zone = "US-EAST-04A")
        \\coreweave_object_storage_bucket_versioning(bucket = files, status = "Enabled")
    ,
        \\{"type":"resource","function":"coreweave_object_storage_bucket","name":"files","file":"infra/a.star","line":1,"column":40,"zone":"US-EAST-04A","arguments":{"zone":"US-EAST-04A"}}
        \\{"type":"resource","function":"coreweave_object_storage_bucket_versioning","name":null,"file":"infra/a.star","line":2,"column":43,"zone":"US-EAST-04A","arguments":{"bucket":{"ref":"coreweave_object_storage_bucket","name":"files","zone":"US-EAST-04A"},"status":"Enabled"}}
        \\{"type":"summary","resources":2,"images":0}
        \\
    );
}

test "flow logs with one name in two regions, and each one says its region" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var configuration: castor.Configuration = undefined;
    try configuration.init(std.testing.allocator, .{});
    defer configuration.deinit(std.testing.allocator);
    try configuration.run("a.star",
        \\account = aws_account(name = "production", id = "222222222222")
        \\for_region = {name: aws_region(account = account, name = name) for name in ["us-east-1", "eu-west-1"]}
        \\vpcs = [aws_vpc(name = "web", region = region, cidr_block = "10.0.0.0/16") for region in for_region.values()]
        \\logs = aws_s3_bucket(name = "logs", region = for_region["us-east-1"])
        \\[aws_flow_log(name = "web", vpc = vpc, traffic_type = "ALL", log_destination = logs) for vpc in vpcs]
    );
    try (castor.JsonShow{ .writer = &output.writer, .folder_path = "." }).show_all(&configuration);
    inline for (.{ "us-east-1", "eu-west-1" }) |region| {
        const start = "\"function\":\"aws_flow_log\",\"name\":\"web\",\"file\":\"a.star\",\"line\":5,\"column\":14,\"account\":\"222222222222\",\"region\":\"" ++ region ++ "\"";
        try std.testing.expect(std.mem.find(u8, output.written(), start) != null);
    }
}

test "a resource of a whole organization has no zone, and its name can be an ID" {
    try expect_lines(
        \\ci = coreweave_iam_service_account(id = "ci", organization_id = "a1b2c3")
        \\idp = coreweave_workload_federation_oidc_config(name = "idp", issuer_url = "https://issuer.example.com", audience = "a")
        \\coreweave_iam_service_account_oidc_trust_config(id = "main", service_account = ci, workload_federation_oidc_config = idp, cel = "true")
    ,
        \\{"type":"resource","function":"coreweave_iam_service_account","name":"ci","file":"infra/a.star","line":1,"column":35,"arguments":{"organization_id":"a1b2c3"}}
        \\{"type":"resource","function":"coreweave_workload_federation_oidc_config","name":"idp","file":"infra/a.star","line":2,"column":48,"arguments":{"issuer_url":"https://issuer.example.com","audience":"a"}}
        \\{"type":"resource","function":"coreweave_iam_service_account_oidc_trust_config","name":"main","file":"infra/a.star","line":3,"column":48,"arguments":{"service_account":{"ref":"coreweave_iam_service_account","name":"ci"},"workload_federation_oidc_config":{"ref":"coreweave_workload_federation_oidc_config","name":"idp"},"cel":"true"}}
        \\{"type":"summary","resources":3,"images":0}
        \\
    );
}

test "each type error has a line, and no summary follows" {
    try expect_lines("a = aws_vpc(name = 1)",
        \\{"type":"error","kind":"type","message":"aws_vpc: missing argument for region","file":"infra/a.star","line":1,"column":12}
        \\{"type":"error","kind":"type","message":"aws_vpc: missing argument for cidr_block","file":"infra/a.star","line":1,"column":12}
        \\{"type":"error","kind":"type","message":"aws_vpc: for parameter name: got int, want str","file":"infra/a.star","line":1,"column":20}
        \\
    );
    try expect_lines("x = = 1",
        \\{"type":"error","kind":"syntax","message":"got '=', want primary expression","file":"infra/a.star","line":1,"column":5}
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
        \\{"type":"error","kind":"evaluation","message":"fail: no","file":"infra/a.star","line":2,"column":9,"calls":[{"function":"inner","file":"infra/a.star","line":2,"column":9},{"function":"<toplevel>","file":"infra/a.star","line":4,"column":6}]}
        \\
    );
}

test "a mistake outside of a function has one call" {
    try expect_lines("fail(\"no\")",
        \\{"type":"error","kind":"evaluation","message":"fail: no","file":"infra/a.star","line":1,"column":5,"calls":[{"function":"<toplevel>","file":"infra/a.star","line":1,"column":5}]}
        \\
    );
}

test "a message that ends inside a character is a string" {
    // alondra cuts a message after 1024 bytes, which is here in the middle of the last one.
    const text = "fail: a" ++ "\\u00e9" ** 508 ++ "\\ufffd";
    try expect_lines("fail(\"a" ++ "é" ** 700 ++ "\")", "{\"type\":\"error\",\"kind\":\"evaluation\",\"message\":\"" ++ text ++
        "\",\"file\":\"infra/a.star\",\"line\":1,\"column\":5,\"calls\":[{\"function\":\"<toplevel>\",\"file\":\"infra/a.star\",\"line\":1,\"column\":5}]}\n");
}

test "an argument that is not UTF-8 keeps its bytes" {
    try expect_lines(
        \\region = aws_region(account = aws_account(name = "production", id = "222222222222"), name = "eu-west-1")
        \\vpc = aws_vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
        \\group = aws_security_group(name = "web", vpc = vpc, description = "web", ingress = [], egress = [])
        \\aws_launch_template(name = "web", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = "é"[1:])
    ,
        \\{"type":"resource","function":"aws_vpc","name":"web","file":"infra/a.star","line":2,"column":14,"account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws_region","name":"eu-west-1","account":"222222222222"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false}}
        \\{"type":"resource","function":"aws_security_group","name":"web","file":"infra/a.star","line":3,"column":27,"account":"222222222222","region":"eu-west-1","arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"222222222222","region":"eu-west-1"},"description":"web","ingress":[],"egress":[]}}
        \\{"type":"resource","function":"aws_launch_template","name":"web","file":"infra/a.star","line":4,"column":20,"account":"222222222222","region":"eu-west-1","arguments":{"region":{"ref":"aws_region","name":"eu-west-1","account":"222222222222"},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.large","security_groups":[{"ref":"aws_security_group","name":"web","account":"222222222222","region":"eu-west-1"}],"user_data":{"base64":"qQ=="}}}
        \\{"type":"summary","resources":3,"images":0}
        \\
    );
}

test "a line says how many type errors castor left out" {
    var output: std.Io.Writer.Allocating = .init(std.testing.allocator);
    defer output.deinit();
    var configuration: castor.Configuration = undefined;
    try configuration.init(std.testing.allocator, .{});
    defer configuration.deinit(std.testing.allocator);
    try std.testing.expectError(error.Failed, configuration.run("a.star", "aws_vpc()\n" ** 100));
    const failure = &configuration.evaluator.failure;
    try std.testing.expect(failure.type_errors_omitted > 0);
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_failure(failure, null);
    var buffer: [64]u8 = undefined;
    const last = try std.fmt.bufPrint(&buffer, "\n{{\"type\":\"omitted\",\"errors\":{d}}}\n", .{failure.type_errors_omitted});
    try std.testing.expect(std.mem.endsWith(u8, output.written(), last));
    try std.testing.expectEqual(failure.type_errors.len + 1, std.mem.countScalar(u8, output.written(), '\n'));
}
