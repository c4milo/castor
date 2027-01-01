//! What the tests of mistakes share: the start of a file, and the message of a failure.
const std = @import("std");
const castor = @import("castor");

/// The names that most of the files of the tests use. A mistake is on the line after them.
pub const preamble =
    \\production = aws.account(name = "production", id = "222222222222")
    \\test = aws.account(name = "test", id = "333333333333")
    \\virginia = aws.region(account = production, name = "us-east-1")
    \\ireland = aws.region(account = production, name = "eu-west-1")
    \\vpc = aws.vpc(name = "a", region = virginia, cidr_block = "10.0.0.0/16")
    \\other_vpc = aws.vpc(name = "b", region = virginia, cidr_block = "10.1.0.0/16")
    \\subnet = aws.subnet(name = "a", vpc = vpc, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
    \\gateway = aws.internet_gateway(name = "a", region = virginia)
    \\far_gateway = aws.internet_gateway(name = "a", region = ireland)
    \\routes = aws.route_table(name = "a", vpc = vpc)
    \\other_routes = aws.route_table(name = "b", vpc = other_vpc)
    \\group = aws.security_group(name = "a", vpc = vpc, description = "a", ingress = [], egress = [])
    \\other_group = aws.security_group(name = "b", vpc = other_vpc, description = "b", ingress = [], egress = [])
    \\trust = [Statement(actions = ["sts:AssumeRole"], principal_service = "ec2.amazonaws.com")]
    \\role = aws.iam_role(name = "a", account = production, assume_role_policy = trust)
    \\test_role = aws.iam_role(name = "a", account = test, assume_role_policy = trust)
    \\test_profile = aws.iam_instance_profile(name = "a", role = test_role)
    \\instance = aws.instance(name = "a", subnet = subnet, image_id = "ami-0123456789abcdef0", instance_type = "m7a.large", security_groups = [group])
    \\volume = aws.volume(name = "a", region = virginia, availability_zone = "us-east-1a", size = 1)
    \\far_volume = aws.volume(name = "b", region = virginia, availability_zone = "us-east-1b", size = 1)
    \\aws.vpc_gateway_attachment(vpc = vpc, internet_gateway = gateway)
    \\
;

pub const Case = struct { []const u8, []const u8 };

/// Runs the source after the preamble. Returns the failure's message, which the caller frees, or null when it has none.
fn failure_of(source: []const u8) !?[]const u8 {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(gpa, u8, &.{ preamble, source });
    defer gpa.free(whole);
    configuration.run("a.star", whole) catch return try gpa.dupe(u8, configuration.evaluator.failure.message());
    return null;
}

pub fn expect_failure(source: []const u8, expected: []const u8) !void {
    const message = try failure_of(source) orelse {
        std.debug.print("no failure for: {s}\n", .{source});
        return error.TestExpectedFailure;
    };
    defer std.testing.allocator.free(message);
    try std.testing.expectEqualStrings(expected, message);
}

pub const Parts = struct { headline: []const u8, note: ?[]const u8 = null, help: ?[]const u8 = null };

/// Compares what castor shows of the mistake with the expected parts.
pub fn expect_parts(source: []const u8, expected: Parts) !void {
    const gpa = std.testing.allocator;
    var configuration: castor.Configuration = undefined;
    try configuration.init(gpa, .{ .needs_project = false });
    defer configuration.deinit(gpa);
    const whole = try std.mem.concat(gpa, u8, &.{ preamble, source });
    defer gpa.free(whole);
    try std.testing.expectError(error.Failed, configuration.run("a.star", whole));
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const report: castor.FailureReport = .{ .failure = &configuration.evaluator.failure, .sources = &.{whole}, .mistake = configuration.mistake() };
    const parts = (try report.find_mistakes(arena.allocator()))[0].parts;
    // A text is easier to read than the bytes that expectEqualDeep prints.
    try std.testing.expectEqualStrings(expected.headline, parts.headline);
    try std.testing.expectEqualDeep(expected, Parts{ .headline = parts.headline, .note = parts.note, .help = parts.help });
}

pub fn expect_success(source: []const u8) !void {
    const message = try failure_of(source) orelse return;
    defer std.testing.allocator.free(message);
    std.debug.print("{s}\nfor: {s}\n", .{ message, source });
    return error.TestUnexpectedFailure;
}

pub fn expect_failures(cases: []const Case) !void {
    for (cases) |case| try expect_failure(case[0], case[1]);
}
