//! What `castor apply --dry-run` writes for declared resources and those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const expect_lines = support.expect_lines;
const expect_output = support.expect_output;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

test "resources that are the same, missing, not compared and not declared" {
    const self = try Test.start(support.vpc_source ++
        \\aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\aws.s3_bucket(name = "example-files", region = region)
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_vpc(session, "10.0.0.0/16");
    // A person can put any character in a tag at AWS, such as one that turns the direction of the text.
    _ = try support.make_gateway(session, &support.named("old\u{202e}"));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ + aws.subnet web-a  a.star:4
        \\ · aws.s3_bucket example-files  a.star:5
        \\ ? aws.internet_gateway old\xe2\x80\xae  igw-00000000000000002
        \\
        \\= 1 unchanged, + 1 new, ? 1 not declared, · 1 not compared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws.subnet","name":"web-a","file":"a.star","line":4,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"missing","action":"create","after":[],"arguments":{"vpc":{"ref":"aws.vpc","name":"web","account":"111122223333","region":"us-east-1"},"cidr_block":"10.0.0.0/24","availability_zone":"us-east-1a","map_public_ip_on_launch":false,"assign_ipv6_address_on_creation":false}}
        \\{"type":"resource","function":"aws.s3_bucket","name":"example-files","file":"a.star","line":5,"column":14,"provider":"aws","account":"111122223333","region":"us-east-1","status":"not_compared","arguments":{"region":{"ref":"aws.region","name":"us-east-1","account":"111122223333"}}}
        \\{"type":"undeclared","provider":"aws","function":"aws.internet_gateway","name":"old\u202e","account":"111122223333","region":"us-east-1","id":"igw-00000000000000002"}
        \\{"type":"summary","create":1,"change":0,"replace":0,"same":1,"different":0,"missing":1,"not_compared":1,"undeclared":1,"data_sources":0,"unchecked":0,"requests":0,"seconds_min":0}
        \\
    );
}

test "what each resource waits for" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1b")
        \\gateway = aws.internet_gateway(name = "web", region = region)
        \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\aws.nat_gateway(name = "web", subnet = subnet, eip = aws.eip(name = "web", region = region))
        \\logs = aws.s3_bucket(name = "example-logs", region = region)
        \\aws.flow_log(name = "web", vpc = web, traffic_type = "ALL", log_destination = logs)
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_subnet(session, try support.make_vpc(session, "10.0.0.0/16"));
    // The VPC and the elastic IP are ready. castor cannot know whether the bucket is.
    _ = try support.make_address(session);
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ± aws.subnet web-a  subnet-00000000000000002  a.star:4
        \\     availability_zone  "us-east-1a" → "us-east-1b"  forces replacement
        \\
        \\ + aws.internet_gateway web  a.star:5
        \\ + aws.vpc_gateway_attachment web, web  a.star:6
        \\ + aws.nat_gateway web  a.star:7
        \\ · aws.s3_bucket example-logs  a.star:8
        \\ + aws.flow_log web  a.star:9
        \\
        \\= 2 unchanged, ± 1 to replace, + 4 new, · 1 not compared
        \\Resources that depend on a replaced one are not marked yet
        \\
    );
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison, .{});
    // A reference to a resource without a name has what identifies it, as in each argument.
    const waits =
        \\"status":"missing","action":"create","after":[{"ref":"aws.subnet","name":"web-a","account":"111122223333","region":"us-east-1"},{"ref":"aws.vpc_gateway_attachment","name":null,"account":"111122223333","region":"us-east-1","vpc":{"ref":"aws.vpc","name":"web","account":"111122223333","region":"us-east-1"},"internet_gateway":{"ref":"aws.internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"vpn_gateway":null}]
    ;
    try testing.expect(std.mem.find(u8, output.written(), waits) != null);
    try testing.expect(std.mem.find(u8, output.written(), "\"status\":\"different\",\"action\":\"replace\",\"after\":[],") != null);
}

test "a resource of CoreWeave beside those of AWS is not compared" {
    const self = try Test.start(support.vpc_source ++
        \\coreweave.object_storage_bucket(name = "files", zone = "US-EAST-04A")
    );
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_output(self,
        \\CoreWeave
        \\
        \\ · coreweave.object_storage_bucket files  a.star:4
        \\
        \\= 1 unchanged, · 1 not compared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"coreweave.object_storage_bucket","name":"files","file":"a.star","line":4,"column":32,"provider":"coreweave","zone":"US-EAST-04A","status":"not_compared","arguments":{"zone":"US-EAST-04A"}}
        \\{"type":"summary","create":0,"change":0,"replace":0,"same":1,"different":0,"missing":0,"not_compared":1,"undeclared":0,"data_sources":0,"unchecked":0,"requests":0,"seconds_min":0}
        \\
    );
}

test "a rule that is the same is not in the output" {
    const self = try Test.start(support.vpc_source ++
        \\office = aws.security_group(name = "office", vpc = web, description = "Test", ingress = [], egress = [])
        \\aws.security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(ip_protocol = "tcp", from_port = 443, to_port = 443, cidr_ip = "10.0.0.0/8"), Ingress(ip_protocol = "tcp", from_port = 8000, to_port = 8080, source_security_group = office), Ingress(ip_protocol = "-1", self = True)], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const rules = &session.service.rules;
    rules.remove_egress(place_of(session, try support.make_group(session, vpc_id, "office", "Test", &support.named("office"))));
    const group = place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    rules.remove_egress(group);
    for ([_][]const u8{ "10.0.0.0/8", "192.0.2.0/24" }) |block| {
        try testing.expect(rules.add(.{ .group = group, .is_egress = false, .protocol = .from("tcp"), .from_port = 443, .to_port = 443, .peer = .{ .block = .from(block) } }));
    }
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws.security_group server  sg-00000000000000003  a.star:5
        \\     ingress  - tcp 443 192.0.2.0/24
        \\              + tcp 8000-8080 aws.security_group "office"
        \\              + all self
        \\
        \\= 2 unchanged, ~ 1 to change
        \\
    );
}

test "masked user data that differs" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\group = aws.security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
        \\server = aws.instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask("hunter2"), disable_api_termination = True)
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const subnet_id = try support.make_subnet(session, vpc_id);
    const group_id = try support.make_group(session, vpc_id, "server", "Test", &support.named("server"));
    _ = try support.make_instance(session, subnet_id, &.{group_id});
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &output.writer, .mode = .no_color }, .{});
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison, .{});
    const written = output.written();
    try testing.expect(std.mem.find(u8, written, "     user_data             castor does not show it  stops the instance\n") != null);
    try testing.expect(std.mem.find(u8, written, "{\"field\":\"user_data\",\"change\":\"while_stopped\"}") != null);
    // Neither the text of the file nor that of the instance, `#!/bin/sh` and `echo hi`.
    for ([_][]const u8{ "hunter2", "aHVudGVyMg", "/bin/sh", "echo", "IyEvYmlu" }) |text| try testing.expectEqual(null, std.mem.find(u8, written, text));
}

test "a masked value of a resource that castor cannot compare" {
    const self = try Test.start(support.vpc_source ++
        \\group = aws.security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
        \\aws.launch_template(name = "server", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask("hunter2"))
    );
    defer self.end();
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison, .{});
    try testing.expectEqual(null, std.mem.find(u8, output.written(), "hunter2"));
}

test "each kind of value that differs" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\group = aws.security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [Egress(cidr_ip = "10.0.0.0/8")])
        \\server = aws.instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.xlarge", security_groups = [group], user_data = "password", disable_api_termination = True)
        \\aws.volume(name = "data", region = region, availability_zone = "us-east-1a", size = 20)
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    try session.call(ec2.CreateTags{ .resources = &.{vpc_id}, .tags = &.{.{ .key = "team", .value = "other" }} });
    const subnet_id = try support.make_subnet(session, vpc_id);
    const group_id = try support.make_group(session, vpc_id, "server", "Test", &support.named("server"));
    const instance_id = try support.make_instance(session, subnet_id, &.{group_id});
    session.service.instances[place_of(session, instance_id)].security_groups[0] = .from("sg-by-hand");
    _ = try session.call(ec2.CreateVolume{ .availability_zone = "us-east-1a", .size = 10, .volume_type = .gp3, .encrypted = true, .client_token = "token", .tag_specifications = &.{.{ .resource_type = .volume, .tags = &support.named("data") }} });
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws.vpc web  vpc-00000000000000001  a.star:3
        \\     tags.team  "other" → "web"
        \\
        \\ ~ aws.security_group server  sg-00000000000000003  a.star:5
        \\     egress  - all 0.0.0.0/0
        \\             + all 10.0.0.0/8
        \\
        \\ ~ aws.instance server  i-00000000000000004  a.star:6
        \\     instance_type         "m7a.large" → "m7a.xlarge"  stops the instance
        \\     security_groups       [sg-by-hand] → [aws.security_group "server"]
        \\     iam_instance_profile  arn:aws:iam::111122223333:instance-profile/Server → None
        \\     user_data             castor does not show it  stops the instance
        \\
        \\ ~ aws.volume data  vol-00000000000000005  a.star:7
        \\     size  10 → 20
        \\
        \\= 1 unchanged, ~ 4 to change (1 stops the instance)
        \\
    );
    // No line has the user data, in the same way as in the text.
    try expect_lines(self,
        \\{"type":"resource","function":"aws.vpc","name":"web","file":"a.star","line":3,"column":14,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws.region","name":"us-east-1","account":"111122223333"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false,"tags":{"team":"web","stage":"live"}},"id":"vpc-00000000000000001","differences":[{"field":"tags","declared":{"team":"web","stage":"live"},"actual":{"stage":"live","team":"other"},"change":"in_place"}]}
        \\{"type":"resource","function":"aws.security_group","name":"server","file":"a.star","line":5,"column":27,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[{"ref":"aws.vpc","name":"web","account":"111122223333","region":"us-east-1"}],"arguments":{"vpc":{"ref":"aws.vpc","name":"web","account":"111122223333","region":"us-east-1"},"description":"Test","ingress":[],"egress":[{"cidr_ip":"10.0.0.0/8","self":false}]},"id":"sg-00000000000000003","differences":[{"field":"egress","declared":[{"cidr_ip":"10.0.0.0/8","self":false}],"actual":[{"id":"sgr-00000000000000001","ip_protocol":"-1","from_port":-1,"to_port":-1,"cidr_ip":"0.0.0.0/0"}],"change":"in_place"}]}
        \\{"type":"resource","function":"aws.instance","name":"server","file":"a.star","line":6,"column":22,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[{"ref":"aws.security_group","name":"server","account":"111122223333","region":"us-east-1"}],"arguments":{"subnet":{"ref":"aws.subnet","name":"web-a","account":"111122223333","region":"us-east-1"},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.xlarge","security_groups":[{"ref":"aws.security_group","name":"server","account":"111122223333","region":"us-east-1"}],"disable_api_termination":true},"id":"i-00000000000000004","differences":[{"field":"instance_type","declared":"m7a.xlarge","actual":"m7a.large","change":"while_stopped"},{"field":"security_groups","declared":[{"ref":"aws.security_group","name":"server","account":"111122223333","region":"us-east-1"}],"actual":["sg-by-hand"],"change":"in_place"},{"field":"iam_instance_profile","declared":null,"actual":"arn:aws:iam::111122223333:instance-profile/Server","change":"in_place"},{"field":"user_data","change":"while_stopped"}]}
        \\{"type":"resource","function":"aws.volume","name":"data","file":"a.star","line":7,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws.region","name":"us-east-1","account":"111122223333"},"availability_zone":"us-east-1a","size":20,"volume_type":"gp3","encrypted":true},"id":"vol-00000000000000005","differences":[{"field":"size","declared":20,"actual":10,"change":"in_place"}]}
        \\{"type":"summary","create":0,"change":4,"replace":0,"same":1,"different":4,"missing":0,"not_compared":0,"undeclared":0,"data_sources":0,"unchecked":0,"requests":0,"seconds_min":0}
        \\
    );
}

test "routes to another type of target than the files declare" {
    const self = try Test.start(support.vpc_source ++
        \\gateway = aws.internet_gateway(name = "web", region = region)
        \\aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\table = aws.route_table(name = "private", vpc = web)
        \\[aws.route(route_table = table, destination_cidr_block = block, internet_gateway = gateway) for block in ["0.0.0.0/0", "192.0.2.0/24"]]
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const gateway_id = try support.make_gateway(session, &support.named("web"));
    try session.call(ec2.AttachInternetGateway{ .vpc_id = vpc_id, .internet_gateway_id = gateway_id });
    const table = place_of(session, try support.make_route_table(session, vpc_id));
    const routes = &session.service.routes;
    try testing.expect(routes.add_route(.{ .table = table, .destination = .from("0.0.0.0/0"), .target = .{ .nat_gateway = .from("nat-by-hand") } }));
    try testing.expect(routes.add_route(.{ .table = table, .destination = .from("192.0.2.0/24"), .target = .{ .xml = .from("<carrierGatewayId>cagw-by-hand</carrierGatewayId>") } }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws.route private, 0.0.0.0/0  a.star:7
        \\     internet_gateway  nat-by-hand → aws.internet_gateway "web"
        \\
        \\ ~ aws.route private, 192.0.2.0/24  a.star:7
        \\     internet_gateway  cagw-by-hand → aws.internet_gateway "web"
        \\
        \\= 4 unchanged, ~ 2 to change
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws.route","name":null,"file":"a.star","line":7,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"route_table":{"ref":"aws.route_table","name":"private","account":"111122223333","region":"us-east-1"},"destination_cidr_block":"0.0.0.0/0","internet_gateway":{"ref":"aws.internet_gateway","name":"web","account":"111122223333","region":"us-east-1"}},"id":null,"differences":[{"field":"internet_gateway","declared":{"ref":"aws.internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"actual":"nat-by-hand","change":"in_place"}]}
        \\{"type":"resource","function":"aws.route","name":null,"file":"a.star","line":7,"column":11,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"route_table":{"ref":"aws.route_table","name":"private","account":"111122223333","region":"us-east-1"},"destination_cidr_block":"192.0.2.0/24","internet_gateway":{"ref":"aws.internet_gateway","name":"web","account":"111122223333","region":"us-east-1"}},"id":null,"differences":[{"field":"internet_gateway","declared":{"ref":"aws.internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"actual":"cagw-by-hand","change":"in_place"}]}
        \\{"type":"summary","create":0,"change":2,"replace":0,"same":4,"different":2,"missing":0,"not_compared":0,"undeclared":0,"data_sources":0,"unchecked":0,"requests":0,"seconds_min":0}
        \\
    );
}

test "two resources at AWS with the name of one" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    for (0..2) |_| _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try testing.expectError(error.SameNameTwice, self.compare());
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_same_name(&self.configuration, self.comparison.same_name.?, &output.writer);
    try testing.expectEqualStrings("aws.vpc \"web\" is two resources at AWS, vpc-00000000000000001 and vpc-00000000000000002. Remove the tag castor:project from one of them", output.written());
}

test "prefix list entries and rules for ICMP" {
    const self = try Test.start(support.vpc_source ++
        \\aws.prefix_list(name = "offices", region = region, address_family = "IPv4", max_entries = 2, entries = [PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon")])
        \\aws.security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(ip_protocol = "icmp", from_port = -1, to_port = -1, cidr_ip = "10.0.0.0/8")], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const list_id = try support.make_connection(session, .@"prefix-list", "offices", "<addressFamily>IPv4</addressFamily><state>create-complete</state><prefixListName>offices</prefixListName><maxEntries>2</maxEntries>", .{});
    session.service.list_members.add(place_of(session, list_id), "<cidr>192.0.2.0/24</cidr><description>Porto</description>");
    session.service.list_members.add(place_of(session, list_id), "<cidr>198.51.100.0/24</cidr>");
    const group = place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("icmp"), .from_port = 8, .to_port = 0, .peer = .{ .block = .from("10.0.0.0/8") } }));
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("icmpv6"), .from_port = -1, .to_port = -1, .peer = .{ .block_ipv6 = .from("::/0") }, .description = .from("All") }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws.prefix_list offices  pl-00000000000000002  a.star:4
        \\     entries  - 192.0.2.0/24 "Porto"
        \\              - 198.51.100.0/24
        \\              + 192.0.2.0/24 "Lisbon"
        \\
        \\ ~ aws.security_group server  sg-00000000000000003  a.star:5
        \\     ingress  - icmp type 8 code 0 10.0.0.0/8
        \\              - icmpv6 ::/0 "All"
        \\              + icmp 10.0.0.0/8
        \\
        \\= 1 unchanged, ~ 2 to change
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws.prefix_list","name":"offices","file":"a.star","line":4,"column":16,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws.region","name":"us-east-1","account":"111122223333"},"address_family":"IPv4","max_entries":2,"entries":[{"cidr":"192.0.2.0/24","description":"Lisbon"}]},"id":"pl-00000000000000002","differences":[{"field":"entries","declared":[{"cidr":"192.0.2.0/24","description":"Lisbon"}],"actual":[{"cidr":"192.0.2.0/24","description":"Porto"},{"cidr":"198.51.100.0/24"}],"change":"in_place"}]}
        \\{"type":"resource","function":"aws.security_group","name":"server","file":"a.star","line":5,"column":19,"provider":"aws","account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"vpc":{"ref":"aws.vpc","name":"web","account":"111122223333","region":"us-east-1"},"description":"Test","ingress":[{"ip_protocol":"icmp","from_port":-1,"to_port":-1,"cidr_ip":"10.0.0.0/8","self":false}],"egress":[]},"id":"sg-00000000000000003","differences":[{"field":"ingress","declared":[{"ip_protocol":"icmp","from_port":-1,"to_port":-1,"cidr_ip":"10.0.0.0/8","self":false}],"actual":[{"id":"sgr-00000000000000001","ip_protocol":"icmp","from_port":8,"to_port":0,"cidr_ip":"10.0.0.0/8"},{"id":"sgr-00000000000000002","ip_protocol":"icmpv6","from_port":-1,"to_port":-1,"cidr_ipv6":"::/0","description":"All"}],"change":"in_place"}]}
        \\{"type":"summary","create":0,"change":2,"replace":0,"same":1,"different":2,"missing":0,"not_compared":0,"undeclared":0,"data_sources":0,"unchecked":0,"requests":0,"seconds_min":0}
        \\
    );
}

test "a replacement, a tag on one side and a rule for the group itself" {
    const self = try Test.start(support.vpc_source ++
        \\aws.security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const tags = [_]ec2.Tag{ .{ .key = "stage", .value = "live" }, .{ .key = "own\"er", .value = "ana" } } ++ support.named("web");
    const vpc = try session.call(ec2.CreateVpc{ .cidr_block = "10.1.0.0/16", .tag_specifications = &.{.{ .resource_type = .vpc, .tags = &tags }} });
    const group_id = try support.make_group(session, vpc.vpc.vpc_id, "server", "Test", &support.named("server"));
    const group = place_of(session, group_id);
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("-1"), .from_port = -1, .to_port = -1, .peer = .{ .group = .from(group_id) } }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ± aws.vpc web  vpc-00000000000000001  a.star:3
        \\     cidr_block   "10.1.0.0/16" → "10.0.0.0/16"  forces replacement
        \\     tags.team    None → "web"
        \\     tags.own"er  "ana" → None
        \\
        \\ ~ aws.security_group server  sg-00000000000000002  a.star:4
        \\     ingress  - all self
        \\
        \\~ 1 to change, ± 1 to replace
        \\Resources that depend on a replaced one are not marked yet
        \\
    );
}

test "two rules of the file that are one rule at AWS" {
    const list_id = "pl-00000000000000002";
    const self = try Test.start(support.vpc_source ++
        \\offices = aws.prefix_list(name = "offices", region = region, address_family = "IPv4", max_entries = 2, entries = [PrefixListEntry(cidr = "192.0.2.0/24")])
        \\aws.security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(from_port = 22, to_port = 22, source_prefix_list = offices), Ingress(from_port = 22, to_port = 22, source_prefix_list_id = "
    ++ list_id ++
        \\")], egress = [])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    const id = try support.make_connection(session, .@"prefix-list", "offices", "<addressFamily>IPv4</addressFamily><state>create-complete</state><prefixListName>offices</prefixListName><maxEntries>2</maxEntries>", .{});
    try testing.expectEqualStrings(list_id, id);
    session.service.list_members.add(place_of(session, id), "<cidr>192.0.2.0/24</cidr>");
    const group = place_of(session, try support.make_group(session, vpc_id, "server", "Test", &support.named("server")));
    session.service.rules.remove_egress(group);
    try testing.expect(session.service.rules.add(.{ .group = group, .is_egress = false, .protocol = .from("tcp"), .from_port = 22, .to_port = 22, .peer = .{ .prefix_list = .from(list_id) } }));
    try expect_output(self,
        \\AWS › production 111122223333 › us-east-1
        \\
        \\ ~ aws.security_group server  sg-00000000000000003  a.star:5
        \\     ingress  two rules of the file are the same rule at AWS
        \\
        \\= 2 unchanged, ~ 1 to change
        \\
    );
}

test "the requests of a comparison, and the time that they need" {
    const self = try Test.start(support.vpc_source);
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try self.compare();
    for ([_]struct { castor.request_limiter.RequestLimiter.Usage, []const u8, []const u8 }{
        .{ .{ .requests = 1 }, "unchanged\n1 request to AWS\n", "\"requests\":1,\"seconds_min\":0}\n" },
        .{ .{ .requests = 60, .duration_ms = 1_000, .slowest_operation = "DescribeVpcAttribute" }, "60 requests to AWS\nAt least 1 second: castor uses half of the limit of DescribeVpcAttribute\n", "\"requests\":60,\"seconds_min\":1,\"slowest_operation\":\"DescribeVpcAttribute\"}\n" },
        .{ .{ .requests = 213, .duration_ms = 14_100, .slowest_operation = "DescribeInstanceAttribute" }, "213 requests to AWS\nAt least 15 seconds: castor uses half of the limit of DescribeInstanceAttribute\n", "\"requests\":213,\"seconds_min\":15,\"slowest_operation\":\"DescribeInstanceAttribute\"}\n" },
    }) |case| {
        var text: std.Io.Writer.Allocating = .init(testing.allocator);
        defer text.deinit();
        try castor.show_comparison(&self.configuration, &self.comparison, .{ .writer = &text.writer, .mode = .no_color }, .{ .usage = case[0] });
        try testing.expect(std.mem.endsWith(u8, text.written(), case[1]));
        text.clearRetainingCapacity();
        const json: castor.JsonShow = .{ .writer = &text.writer, .folder_path = "." };
        try json.show_comparison(&self.configuration, &self.comparison, case[0]);
        try testing.expect(std.mem.endsWith(u8, text.written(), case[2]));
    }
}
