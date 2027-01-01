//! Declares the network of each customer in `requests.jsonl`. A service with gRPC or HTTP does the same with the message of
//! each request. castor calls no provider here: the service gets the resources that the file declares.
const std = @import("std");
const castor = @import("castor");

const Subnet = castor.ResourceType("aws.subnet");

const requests_bytes_max = 1 << 20;
/// Enough for this file, and less than the default. The program allocates it once.
const heap_bytes = 16 << 20;

/// `network.star` uses this type by its name.
const Zone = struct { name: []const u8, index: u8, is_public: bool = false };

/// Each field is an argument of `main` in `network.star`.
const Request = struct {
    customer: []const u8,
    region: []const u8,
    cidr_block: []const u8,
    zones: []const Zone,
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    var buffer: [4096]u8 = undefined;
    var stdout = std.Io.File.stdout().writerStreaming(init.io, &buffer);
    const requests = try std.Io.Dir.cwd().readFileAlloc(init.io, "requests.jsonl", arena, .limited(requests_bytes_max));

    var configuration: castor.Configuration = undefined;
    try configuration.init(init.gpa, .{ .heap_bytes = heap_bytes });
    defer configuration.deinit(init.gpa);
    var lines = std.mem.tokenizeScalar(u8, requests, '\n');
    while (lines.next()) |line| {
        const request = try std.json.parseFromSliceLeaky(Request, arena, line, .{});
        try answer(&configuration, request, &stdout.interface);
    }
    try stdout.interface.flush();
}

fn answer(configuration: *castor.Configuration, request: Request, output: *std.Io.Writer) !void {
    // One configuration serves all requests, one after the other.
    configuration.reset();
    declare(configuration, request) catch {
        const failure = &configuration.evaluator.failure;
        return output.print("{s}: refused ({t}): {s}\n", .{ request.customer, failure.kind, failure.message() });
    };
    try output.print("{s}:\n", .{request.customer});
    var subnets = configuration.resources.all(Subnet);
    while (subnets.next()) |subnet| {
        try output.print("  {s} {s} in {s}\n", .{ subnet.name, subnet.cidr_block, subnet.availability_zone });
    }
}

fn declare(configuration: *castor.Configuration, request: Request) !void {
    try configuration.define_type(Zone);
    try configuration.call("network.star", @embedFile("network.star"), "main", request);
}
