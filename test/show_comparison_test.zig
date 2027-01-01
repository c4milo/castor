//! What `castor apply --dry-run` writes for declared resources and those of the fake EC2.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");
const support = @import("comparison_support.zig");

const ec2 = aws.ec2;
const place_of = support.place_of;
const Test = support.Test;
const testing = std.testing;

fn expect_output(self: *Test, expected: []const u8) !void {
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, &output.writer);
    try testing.expectEqualStrings(expected, output.written());
}

fn expect_lines(self: *Test, expected: []const u8) !void {
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    try testing.expectEqualStrings(expected, output.written());
}

test "resources that are the same, missing, not compared and not declared" {
    const self = try Test.start(support.vpc_source ++
        \\aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\aws_s3_bucket(name = "example-files", region = region)
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_vpc(session, "10.0.0.0/16");
    // A person can put any character in a tag at AWS, such as one that turns the direction of the text.
    _ = try support.make_gateway(session, &.{.{ .key = "castor:name", .value = "old\u{202e}" }});
    try expect_output(self,
        \\aws_subnet "web-a"  # a.star:4
        \\    create
        \\
        \\aws_s3_bucket "example-files"  # a.star:5
        \\    castor cannot compare this type yet
        \\
        \\aws_internet_gateway "old\xe2\x80\xae" is igw-00000000000000002 in aws_region "us-east-1" in aws_account "production" (111122223333), and the files do not declare it
        \\
        \\1 to create, 0 to change, 0 to replace, 1 the same, 1 not compared, 1 not declared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws_subnet","name":"web-a","file":"a.star","line":4,"column":11,"account":"111122223333","region":"us-east-1","status":"missing","action":"create","after":[],"arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"cidr_block":"10.0.0.0/24","availability_zone":"us-east-1a","map_public_ip_on_launch":false,"assign_ipv6_address_on_creation":false}}
        \\{"type":"resource","function":"aws_s3_bucket","name":"example-files","file":"a.star","line":5,"column":14,"account":"111122223333","region":"us-east-1","status":"not_compared","arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"}}}
        \\{"type":"undeclared","function":"aws_internet_gateway","name":"old\u202e","account":"111122223333","region":"us-east-1","id":"igw-00000000000000002"}
        \\{"type":"summary","create":1,"change":0,"replace":0,"same":1,"different":0,"missing":1,"not_compared":1,"undeclared":1,"data_sources":0,"unchecked":0}
        \\
    );
}

test "resources without a name from one line are one entry with the number of those that are not ready" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\acl = aws_network_acl(name = "web", vpc = web)
        \\def allow(number: int) -> None:
        \\    aws_network_acl_entry(network_acl = acl, rule_number = number, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
        \\    aws_network_acl_entry(network_acl = acl, egress = True, rule_number = number, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
        \\[allow(number) for number in range(1, 5)]
        \\aws_subnet_network_acl_association(subnet = subnet, network_acl = acl)
        \\group = aws_security_group(name = "web", vpc = web, description = "web", ingress = [], egress = [])
        \\aws_instance(name = "web", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    );
    defer self.end();
    const session = self.client.virginia;
    const vpc_id = try support.make_vpc(session, "10.0.0.0/16");
    _ = try support.make_subnet(session, vpc_id);
    // The first rule for the traffic to the subnet is there, and three of the four rules for the traffic from it.
    const rule = "<item><ruleNumber>{d}</ruleNumber><protocol>-1</protocol><ruleAction>allow</ruleAction><egress>{}</egress><cidrBlock>0.0.0.0/0</cidrBlock></item>";
    _ = try support.make_connection(session, .@"network-acl", "web", "<vpcId>{s}</vpcId><default>false</default><entrySet>" ++ rule ** 4 ++ "</entrySet>", .{ vpc_id, 1, false, 1, true, 2, true, 3, true });
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show_comparison(&self.configuration, &self.comparison, &output.writer);
    const line =
        \\    create, after 3 aws_network_acl_entry (a.star:7), aws_network_acl_entry (a.star:8), aws_subnet_network_acl_association (a.star:10), aws_security_group "web"
        \\
    ;
    errdefer std.debug.print("{s}", .{output.written()});
    try testing.expect(std.mem.find(u8, output.written(), line) != null);
}

test "what each resource waits for" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1b")
        \\gateway = aws_internet_gateway(name = "web", region = region)
        \\aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
        \\aws_nat_gateway(name = "web", subnet = subnet, eip = aws_eip(name = "web", region = region))
        \\logs = aws_s3_bucket(name = "example-logs", region = region)
        \\aws_flow_log(name = "web", vpc = web, traffic_type = "ALL", log_destination = logs)
    );
    defer self.end();
    const session = self.client.virginia;
    _ = try support.make_subnet(session, try support.make_vpc(session, "10.0.0.0/16"));
    // The VPC and the elastic IP are ready. castor cannot know whether the bucket is.
    _ = try support.make_address(session);
    try expect_output(self,
        \\aws_subnet "web-a"  # a.star:4
        \\    replace
        \\    castor does not show yet which resources inside it need a replacement too
        \\    ID subnet-00000000000000002
        \\    availability_zone: only a new resource can have the value of the file
        \\        file: "us-east-1b"
        \\        AWS:  "us-east-1a"
        \\
        \\aws_internet_gateway "web"  # a.star:5
        \\    create
        \\
        \\aws_vpc_gateway_attachment  # a.star:6
        \\    create, after aws_internet_gateway "web"
        \\
        \\aws_nat_gateway "web"  # a.star:7
        \\    create, after aws_subnet "web-a", aws_vpc_gateway_attachment (a.star:6)
        \\
        \\aws_s3_bucket "example-logs"  # a.star:8
        \\    castor cannot compare this type yet
        \\
        \\aws_flow_log "web"  # a.star:9
        \\    create, after aws_s3_bucket "example-logs"
        \\
        \\4 to create, 0 to change, 1 to replace, 2 the same, 1 not compared, 0 not declared
        \\
    );
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    // A reference to a resource without a name has what identifies it, as in each argument.
    const waits =
        \\"status":"missing","action":"create","after":[{"ref":"aws_subnet","name":"web-a","account":"111122223333","region":"us-east-1"},{"ref":"aws_vpc_gateway_attachment","name":null,"account":"111122223333","region":"us-east-1","vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"internet_gateway":{"ref":"aws_internet_gateway","name":"web","account":"111122223333","region":"us-east-1"},"vpn_gateway":null}]
    ;
    try testing.expect(std.mem.find(u8, output.written(), waits) != null);
    try testing.expect(std.mem.find(u8, output.written(), "\"status\":\"different\",\"action\":\"replace\",\"after\":[],") != null);
}

test "a resource of CoreWeave beside those of AWS is not compared" {
    const self = try Test.start(support.vpc_source ++
        \\coreweave_object_storage_bucket(name = "files", zone = "US-EAST-04A")
    );
    defer self.end();
    _ = try support.make_vpc(self.client.virginia, "10.0.0.0/16");
    try expect_output(self,
        \\coreweave_object_storage_bucket "files"  # a.star:4
        \\    castor cannot compare this type yet
        \\
        \\0 to create, 0 to change, 0 to replace, 1 the same, 1 not compared, 0 not declared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"coreweave_object_storage_bucket","name":"files","file":"a.star","line":4,"column":32,"zone":"US-EAST-04A","status":"not_compared","arguments":{"zone":"US-EAST-04A"}}
        \\{"type":"summary","create":0,"change":0,"replace":0,"same":1,"different":0,"missing":0,"not_compared":1,"undeclared":0,"data_sources":0,"unchecked":0}
        \\
    );
}

test "masked user data that differs" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
        \\server = aws_instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask("hunter2"), disable_api_termination = True)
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
    try castor.show_comparison(&self.configuration, &self.comparison, &output.writer);
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    const written = output.written();
    try testing.expect(std.mem.find(u8, written, "    user_data: AWS can change it while the instance is stopped\n") != null);
    try testing.expect(std.mem.find(u8, written, "{\"field\":\"user_data\",\"change\":\"while_stopped\"}") != null);
    // Neither the text of the file nor that of the instance, `#!/bin/sh` and `echo hi`.
    for ([_][]const u8{ "hunter2", "aHVudGVyMg", "/bin/sh", "echo", "IyEvYmlu" }) |text| try testing.expectEqual(null, std.mem.find(u8, written, text));
}

test "a masked value of a resource that castor cannot compare" {
    const self = try Test.start(support.vpc_source ++
        \\group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [])
        \\aws_launch_template(name = "server", region = region, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group], user_data = mask("hunter2"))
    );
    defer self.end();
    try self.compare();
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_comparison(&self.configuration, &self.comparison);
    try testing.expectEqual(null, std.mem.find(u8, output.written(), "hunter2"));
}

test "each kind of value that differs" {
    const self = try Test.start(support.vpc_source ++
        \\subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
        \\group = aws_security_group(name = "server", vpc = web, description = "Test", ingress = [], egress = [Egress(cidr_ip = "10.0.0.0/8")])
        \\server = aws_instance(name = "server", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.xlarge", security_groups = [group], user_data = "password", disable_api_termination = True)
        \\aws_volume(name = "data", region = region, availability_zone = "us-east-1a", size = 20)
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
        \\aws_vpc "web"  # a.star:3
        \\    change
        \\    ID vpc-00000000000000001
        \\    tags: AWS can change it
        \\        file: {"team": "web", "stage": "live"}
        \\        AWS:  {"stage": "live", "team": "other"}
        \\
        \\aws_security_group "server"  # a.star:5
        \\    change, after aws_vpc "web"
        \\    ID sg-00000000000000003
        \\    egress: AWS can change it
        \\        file: [Egress(cidr_ip = "10.0.0.0/8")]
        \\        AWS:  [-1 0.0.0.0/0]
        \\
        \\aws_instance "server"  # a.star:6
        \\    change, after aws_security_group "server"
        \\    ID i-00000000000000004
        \\    instance_type: AWS can change it while the instance is stopped
        \\        file: "m7a.xlarge"
        \\        AWS:  "m7a.large"
        \\    security_groups: AWS can change it
        \\        file: [aws_security_group "server"]
        \\        AWS:  [sg-by-hand]
        \\    iam_instance_profile: AWS can change it
        \\        file: None
        \\        AWS:  arn:aws:iam::111122223333:instance-profile/Server
        \\    user_data: AWS can change it while the instance is stopped
        \\
        \\aws_volume "data"  # a.star:7
        \\    change
        \\    ID vol-00000000000000005
        \\    size: AWS can change it
        \\        file: 20
        \\        AWS:  10
        \\
        \\0 to create, 4 to change, 0 to replace, 1 the same, 0 not compared, 0 not declared
        \\
    );
    // No line has the user data, in the same way as in the text.
    try expect_lines(self,
        \\{"type":"resource","function":"aws_vpc","name":"web","file":"a.star","line":3,"column":14,"account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"},"cidr_block":"10.0.0.0/16","enable_dns_support":true,"enable_dns_hostnames":false,"tags":{"team":"web","stage":"live"}},"id":"vpc-00000000000000001","differences":[{"field":"tags","declared":{"team":"web","stage":"live"},"actual":{"stage":"live","team":"other"},"change":"in_place"}]}
        \\{"type":"resource","function":"aws_security_group","name":"server","file":"a.star","line":5,"column":27,"account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"}],"arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"description":"Test","ingress":[],"egress":[{"cidr_ip":"10.0.0.0/8","self":false}]},"id":"sg-00000000000000003","differences":[{"field":"egress","declared":[{"cidr_ip":"10.0.0.0/8","self":false}],"actual":[{"id":"sgr-00000000000000001","ip_protocol":"-1","from_port":-1,"to_port":-1,"cidr_ip":"0.0.0.0/0"}],"change":"in_place"}]}
        \\{"type":"resource","function":"aws_instance","name":"server","file":"a.star","line":6,"column":22,"account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[{"ref":"aws_security_group","name":"server","account":"111122223333","region":"us-east-1"}],"arguments":{"subnet":{"ref":"aws_subnet","name":"web-a","account":"111122223333","region":"us-east-1"},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.xlarge","security_groups":[{"ref":"aws_security_group","name":"server","account":"111122223333","region":"us-east-1"}],"disable_api_termination":true},"id":"i-00000000000000004","differences":[{"field":"instance_type","declared":"m7a.xlarge","actual":"m7a.large","change":"while_stopped"},{"field":"security_groups","declared":[{"ref":"aws_security_group","name":"server","account":"111122223333","region":"us-east-1"}],"actual":["sg-by-hand"],"change":"in_place"},{"field":"iam_instance_profile","declared":null,"actual":"arn:aws:iam::111122223333:instance-profile/Server","change":"in_place"},{"field":"user_data","change":"while_stopped"}]}
        \\{"type":"resource","function":"aws_volume","name":"data","file":"a.star","line":7,"column":11,"account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"},"availability_zone":"us-east-1a","size":20,"volume_type":"gp3","encrypted":true},"id":"vol-00000000000000005","differences":[{"field":"size","declared":20,"actual":10,"change":"in_place"}]}
        \\{"type":"summary","create":0,"change":4,"replace":0,"same":1,"different":4,"missing":0,"not_compared":0,"undeclared":0,"data_sources":0,"unchecked":0}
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
    try testing.expectEqualStrings("aws_vpc \"web\" is two resources at AWS, vpc-00000000000000001 and vpc-00000000000000002. Remove the tag castor:name from one of them", output.written());
}

test "prefix list entries and rules for ICMP" {
    const self = try Test.start(support.vpc_source ++
        \\aws_prefix_list(name = "offices", region = region, address_family = "IPv4", max_entries = 2, entries = [PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon")])
        \\aws_security_group(name = "server", vpc = web, description = "Test", ingress = [Ingress(ip_protocol = "icmp", from_port = -1, to_port = -1, cidr_ip = "10.0.0.0/8")], egress = [])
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
        \\aws_prefix_list "offices"  # a.star:4
        \\    change
        \\    ID pl-00000000000000002
        \\    entries: AWS can change it
        \\        file: [PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon")]
        \\        AWS:  [PrefixListEntry(cidr = "192.0.2.0/24", description = "Porto"), PrefixListEntry(cidr = "198.51.100.0/24")]
        \\
        \\aws_security_group "server"  # a.star:5
        \\    change
        \\    ID sg-00000000000000003
        \\    ingress: AWS can change it
        \\        file: [Ingress(ip_protocol = "icmp", from_port = -1, to_port = -1, cidr_ip = "10.0.0.0/8")]
        \\        AWS:  [icmp type 8 code 0 10.0.0.0/8, icmpv6 ::/0 "All"]
        \\
        \\0 to create, 2 to change, 0 to replace, 1 the same, 0 not compared, 0 not declared
        \\
    );
    try expect_lines(self,
        \\{"type":"resource","function":"aws_prefix_list","name":"offices","file":"a.star","line":4,"column":16,"account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"region":{"ref":"aws_region","name":"us-east-1","account":"111122223333"},"address_family":"IPv4","max_entries":2,"entries":[{"cidr":"192.0.2.0/24","description":"Lisbon"}]},"id":"pl-00000000000000002","differences":[{"field":"entries","declared":[{"cidr":"192.0.2.0/24","description":"Lisbon"}],"actual":[{"cidr":"192.0.2.0/24","description":"Porto"},{"cidr":"198.51.100.0/24"}],"change":"in_place"}]}
        \\{"type":"resource","function":"aws_security_group","name":"server","file":"a.star","line":5,"column":19,"account":"111122223333","region":"us-east-1","status":"different","action":"change","after":[],"arguments":{"vpc":{"ref":"aws_vpc","name":"web","account":"111122223333","region":"us-east-1"},"description":"Test","ingress":[{"ip_protocol":"icmp","from_port":-1,"to_port":-1,"cidr_ip":"10.0.0.0/8","self":false}],"egress":[]},"id":"sg-00000000000000003","differences":[{"field":"ingress","declared":[{"ip_protocol":"icmp","from_port":-1,"to_port":-1,"cidr_ip":"10.0.0.0/8","self":false}],"actual":[{"id":"sgr-00000000000000001","ip_protocol":"icmp","from_port":8,"to_port":0,"cidr_ip":"10.0.0.0/8"},{"id":"sgr-00000000000000002","ip_protocol":"icmpv6","from_port":-1,"to_port":-1,"cidr_ipv6":"::/0","description":"All"}],"change":"in_place"}]}
        \\{"type":"summary","create":0,"change":2,"replace":0,"same":1,"different":2,"missing":0,"not_compared":0,"undeclared":0,"data_sources":0,"unchecked":0}
        \\
    );
}
