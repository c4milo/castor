//! The EBS direct APIs of the fake, and `RegisterImage`, which makes an AMI from a snapshot. They check what the real ones check: the
//! checksum of each block, and the number and the checksum of all the blocks at the end.
const std = @import("std");
const aws = @import("aws");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");
const resource_module = @import("resource.zig");
const stdx = @import("stdx");

const Call = ec2_module.Call;
const Resource = resource_module.Resource;
const ResourceType = resource_module.ResourceType;
const Writer = std.Io.Writer;

pub const Response = struct { status: u16, body: []const u8 = "", error_type: []const u8 = "" };

/// The blocks that a snapshot has.
pub const Blocks = struct {
    checksums: [limits.snapshot_blocks_max]?aws.ebs.Checksum = @splat(null),
    /// How many requests wrote a block.
    writes: usize = 0,
    size_gib: u32 = 0,
    /// Whether the snapshot stays pending after the end, until the test sets its state.
    is_slow: bool = false,
    is_ended: bool = false,
};

/// A call of an operation of the library, in place of its HTTP request. ebs_test.zig of the library has the requests.
pub fn respond(ec2: *ec2_module.Ec2, operation: anytype, buffer: []u8) Writer.Error!Response {
    const Operation = @TypeOf(operation);
    if (Operation == aws.ebs.StartSnapshot) return start(ec2, operation, buffer);
    const resource = ec2.find(operation.snapshot_id) orelse return refuse(buffer, 404, "ResourceNotFoundException", "The snapshot does not exist");
    if (!is_pending(resource) or blocks_of(ec2, resource).is_ended) return refuse(buffer, 400, "ValidationException", "The snapshot is not pending");
    return if (Operation == aws.ebs.PutSnapshotBlock) put(ec2, resource, operation, buffer) else complete(ec2, resource, operation, buffer);
}

fn start(ec2: *ec2_module.Ec2, operation: aws.ebs.StartSnapshot, buffer: []u8) Writer.Error!Response {
    for (ec2.resources[0..ec2.resources_len]) |*known| {
        if (known.type == .snapshot and std.mem.eql(u8, known.group_name.slice(), operation.client_token)) return write_id(known, buffer);
    }
    const resource = ec2.add(.snapshot) orelse return refuse(buffer, 402, "ServiceQuotaExceededException", "too many snapshots");
    // The token of a snapshot has the place of the name of a security group.
    resource.group_name = .from(operation.client_token);
    resource.description = .from(operation.description);
    ec2.blocks[ec2.resources_len - 1] = .{ .size_gib = operation.volume_size };
    for (operation.tags) |tag| _ = resource.set_tag(tag.key, tag.value);
    try set_state(resource, "pending");
    return write_id(resource, buffer);
}

fn write_id(resource: *const Resource, buffer: []u8) Writer.Error!Response {
    var writer: Writer = .fixed(buffer);
    try writer.print("{{\"SnapshotId\":\"{s}\",\"Status\":\"pending\"}}", .{resource.id.slice()});
    return .{ .status = 201, .body = writer.buffered() };
}

fn put(ec2: *ec2_module.Ec2, resource: *Resource, operation: aws.ebs.PutSnapshotBlock, buffer: []u8) Writer.Error!Response {
    var checksum: aws.ebs.Checksum = undefined;
    crypto().hash.sha256(&checksum, operation.block_data) catch unreachable;
    if (!std.mem.eql(u8, &checksum, &operation.checksum)) return refuse(buffer, 400, "ValidationException", "The checksum is wrong");
    const blocks = blocks_of(ec2, resource);
    if (operation.block_index >= blocks.checksums.len) return refuse(buffer, 400, "ValidationException", "The block is not in the volume");
    blocks.checksums[operation.block_index] = checksum;
    blocks.writes += 1;
    return .{ .status = 201 };
}

fn complete(ec2: *ec2_module.Ec2, resource: *Resource, operation: aws.ebs.CompleteSnapshot, buffer: []u8) Writer.Error!Response {
    var all = stdx.crypto.hash.Sha256.init(crypto()) catch unreachable;
    var count: u32 = 0;
    for (blocks_of(ec2, resource).checksums) |checksum| {
        all.update(&(checksum orelse continue));
        count += 1;
    }
    var checksum_of_all: aws.ebs.Checksum = undefined;
    all.final(&checksum_of_all);
    if (count != operation.changed_blocks_count or !std.mem.eql(u8, &checksum_of_all, &operation.checksum)) return refuse(buffer, 400, "ValidationException", "The blocks are not complete");
    const blocks = blocks_of(ec2, resource);
    blocks.is_ended = true;
    if (!blocks.is_slow) try set_state(resource, "completed");
    return .{ .status = 202, .body = "{\"Status\":\"pending\"}" };
}

/// A hash needs no random bytes.
fn crypto() stdx.crypto.Context {
    return stdx.crypto.init(.detect(), undefined);
}

pub fn blocks_of(ec2: *ec2_module.Ec2, resource: *const Resource) *Blocks {
    const index = resource - @as([*]const Resource, &ec2.resources);
    return &ec2.blocks[index];
}

/// Writes the description and the state of a snapshot into its XML.
pub fn set_state(resource: *Resource, state: []const u8) Writer.Error!void {
    var writer: Writer = .fixed(&resource.xml.bytes);
    try writer.print("<description>{s}</description><status>{s}</status>", .{ resource.description.slice(), state });
    resource.xml.len = writer.end;
}

fn has_state(resource: *const Resource, comptime state: []const u8) bool {
    return std.mem.find(u8, resource.xml.slice(), "<status>" ++ state ++ "</status>") != null;
}

fn is_pending(resource: *const Resource) bool {
    return has_state(resource, "pending");
}

fn refuse(buffer: []u8, status: u16, code: []const u8, message: []const u8) Writer.Error!Response {
    var writer: Writer = .fixed(buffer);
    try writer.print("{{\"Message\":\"{s}\"}}", .{message});
    return .{ .status = status, .body = writer.buffered(), .error_type = code };
}

/// AWS makes an AMI only from a snapshot that is complete, and the name of an AMI is unique in a region.
pub fn register_image(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    var name_buffer: Call.Buffer = undefined;
    const snapshot_id = call.form.get(&buffer, "BlockDeviceMapping.1.Ebs.SnapshotId", .{}) orelse return "MissingParameter";
    const snapshot = call.ec2.find(snapshot_id) orelse return ResourceType.snapshot.not_found_code();
    if (!has_state(snapshot, "completed")) return "InvalidParameterValue";
    const name = call.form.get(&name_buffer, "Name", .{}) orelse return "MissingParameter";
    var xml_buffer: [limits.text_bytes_max]u8 = undefined;
    const xml = std.fmt.bufPrint(&xml_buffer, "<name>{s}</name><imageState>available</imageState>", .{name}) catch return "InvalidAMIName.Malformed";
    for (call.ec2.resources[0..call.ec2.resources_len]) |*other| {
        if (other.type == .image and std.mem.eql(u8, other.xml.slice(), xml)) return "InvalidAMIName.Duplicate";
    }
    const image = call.add(.image) orelse return "ResourceLimitExceeded";
    image.xml = .from(xml);
    if (call.add_tags(image)) |code| return code;
    try call.writer.print("<imageId>{s}</imageId>", .{image.id.slice()});
    return null;
}
