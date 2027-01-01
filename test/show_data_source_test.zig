//! What `castor show` writes for data sources, before castor has read them.
const std = @import("std");
const castor = @import("castor");

const testing = std.testing;

const source =
    \\production = aws_account(name = "production", id = "222222222222")
    \\virginia = aws_region(account = production, name = "us-east-1")
    \\shared = aws.data.vpc(region = virginia, id = "vpc-0123456789abcdef0", cidr_block = "10.0.0.0/16")
    \\near = aws.data.subnet(region = virginia, tags = {"tier": "private"})
    \\aws_subnet(name = "web", vpc = shared, cidr_block = "10.1.0.0/24", availability_zone = "us-east-1a")
    \\group = aws_security_group(name = "web", vpc = shared, description = "web", ingress = [], egress = [])
    \\aws_instance(name = "web", subnet = near, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
;

fn start(configuration: *castor.Configuration) !void {
    try configuration.init(testing.allocator, .{});
    errdefer configuration.deinit(testing.allocator);
    configuration.run("a.star", source) catch {
        std.debug.print("{f}", .{configuration.evaluator.failure});
        return error.TestUnexpectedFailure;
    };
}

test "the text has each data source and each check that waits" {
    var configuration: castor.Configuration = undefined;
    try start(&configuration);
    defer configuration.deinit(testing.allocator);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    try castor.show(&configuration, .{ .writer = &output.writer, .mode = .no_color });
    try testing.expectEqualStrings(
        \\aws.data.vpc "vpc-0123456789abcdef0"  # a.star:3, not read yet
        \\    region     = aws_region "us-east-1" in aws_account "production" (222222222222)
        \\    cidr_block = "10.0.0.0/16"
        \\
        \\aws.data.subnet(tags = {"tier": "private"})  # a.star:4, not read yet
        \\    region            = aws_region "us-east-1" in aws_account "production" (222222222222)
        \\    vpc               = not read yet
        \\    cidr_block        = not read yet
        \\    availability_zone = not read yet
        \\
        \\aws_subnet "web"  # a.star:5
        \\    vpc                             = aws.data.vpc "vpc-0123456789abcdef0"
        \\    cidr_block                      = "10.1.0.0/24"
        \\    availability_zone               = "us-east-1a"
        \\    map_public_ip_on_launch         = False
        \\    assign_ipv6_address_on_creation = False
        \\    not checked yet: cidr_block, which needs cidr_block of aws.data.vpc "vpc-0123456789abcdef0"
        \\    not checked: cidr_block, because castor does not read the other subnets of aws.data.vpc "vpc-0123456789abcdef0"
        \\    not checked yet: cidr_block, which needs cidr_block of aws.data.subnet(tags = {"tier": "private"})
        \\    not checked yet: vpc, which needs owner of aws.data.vpc "vpc-0123456789abcdef0"
        \\
        \\aws_security_group "web"  # a.star:6
        \\    vpc         = aws.data.vpc "vpc-0123456789abcdef0"
        \\    description = "web"
        \\    ingress     = []
        \\    egress      = []
        \\
        \\aws_instance "web"  # a.star:7
        \\    subnet                  = aws.data.subnet(tags = {"tier": "private"})
        \\    image_id                = "ami-0123456789abcdef0"
        \\    instance_type           = "m7a.large"
        \\    security_groups         = [aws_security_group "web"]
        \\    disable_api_termination = False
        \\    not checked yet: security_groups, which needs vpc of aws.data.subnet(tags = {"tier": "private"})
        \\
        \\3 resources and 2 data sources
        \\castor show did not read the data sources. castor apply --dry-run reads them, and does 4 more checks
        \\
    , output.written());
}

test "the JSON has each data source and each check that waits" {
    var configuration: castor.Configuration = undefined;
    try start(&configuration);
    defer configuration.deinit(testing.allocator);
    var output: std.Io.Writer.Allocating = .init(testing.allocator);
    defer output.deinit();
    const json: castor.JsonShow = .{ .writer = &output.writer, .folder_path = "." };
    try json.show_all(&configuration);
    try testing.expectEqualStrings(
        \\{"type":"data_source","function":"aws.data.vpc","file":"a.star","line":3,"column":22,"account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"},"read":false,"values":{"cidr_block":"10.0.0.0/16"},"unknown":[]}
        \\{"type":"data_source","function":"aws.data.subnet","file":"a.star","line":4,"column":23,"account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}},"read":false,"values":{},"unknown":["vpc","cidr_block","availability_zone"]}
        \\{"type":"resource","function":"aws_subnet","name":"web","file":"a.star","line":5,"column":11,"account":"222222222222","region":"us-east-1","arguments":{"vpc":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"cidr_block":"10.1.0.0/24","availability_zone":"us-east-1a","map_public_ip_on_launch":false,"assign_ipv6_address_on_creation":false},"unchecked":[{"parameter":"cidr_block","needs":"cidr_block","data_source":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"reason":"after_read"},{"parameter":"cidr_block","needs":"subnet","data_source":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"reason":"not_read"},{"parameter":"cidr_block","needs":"cidr_block","data_source":{"ref":"aws.data.subnet","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}}},"reason":"after_read"},{"parameter":"vpc","needs":"owner","data_source":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"reason":"after_read"}]}
        \\{"type":"resource","function":"aws_security_group","name":"web","file":"a.star","line":6,"column":27,"account":"222222222222","region":"us-east-1","arguments":{"vpc":{"ref":"aws.data.vpc","account":"222222222222","region":"us-east-1","selector":{"id":"vpc-0123456789abcdef0"}},"description":"web","ingress":[],"egress":[]}}
        \\{"type":"resource","function":"aws_instance","name":"web","file":"a.star","line":7,"column":13,"account":"222222222222","region":"us-east-1","arguments":{"subnet":{"ref":"aws.data.subnet","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}}},"image_id":"ami-0123456789abcdef0","instance_type":"m7a.large","security_groups":[{"ref":"aws_security_group","name":"web","account":"222222222222","region":"us-east-1"}],"disable_api_termination":false},"unchecked":[{"parameter":"security_groups","needs":"vpc","data_source":{"ref":"aws.data.subnet","account":"222222222222","region":"us-east-1","selector":{"tags":{"tier":"private"}}},"reason":"after_read"}]}
        \\{"type":"summary","resources":3,"images":0,"data_sources":2,"unchecked":5}
        \\
    , output.written());
}
