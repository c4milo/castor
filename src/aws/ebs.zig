//! The EBS direct APIs, which write a snapshot without a volume or an instance. `StartSnapshot` makes a pending snapshot,
//! `PutSnapshotBlock` writes one block of it, and `CompleteSnapshot` ends it. Each operation has its own
//! path, which the types of AWS's other services do not support. So these types are written by hand from the EBS direct APIs
//! Reference.
//!
//! The snapshot is one of Amazon EC2 too: `ec2.DescribeSnapshots` gives its state.
const std = @import("std");
const colibri = @import("colibri");
const limits = @import("limits.zig");
const find_json_text = @import("response.zig").find_json_text;
const RequestRate = @import("ec2/request_rate.zig").RequestRate;
const stdx = @import("stdx");

const base64 = stdx.encoding.base64;
const json = stdx.encoding.json;
const CpuFeatures = stdx.platform.CpuFeatures;
const Field = colibri.http.Field;

pub const service = service_metadata;
const service_metadata = struct {
    pub const endpoint_prefix = "ebs";
};

/// The bytes of a block. A request has a whole block.
pub const block_bytes: usize = limits.ebs_block_bytes;
pub const Checksum = [stdx.crypto.hash.sha256_len]u8;

pub const Error = error{ InvalidParameter, NoSpaceLeft };

/// A request before its signature. `aws.Request.sign` takes it from `write_message`.
pub const Message = struct {
    method: []const u8 = "POST",
    path: []const u8,
    headers: [headers_max]Field = undefined,
    headers_len: usize = 0,
    body: []const u8 = "",
    /// Whether the signature leaves the body out, as AWS's own clients do for a block. The signed checksum still covers it.
    has_unsigned_body: bool = false,

    const headers_max = 4;

    fn init(path: []const u8, headers: []const Field) Message {
        var message: Message = .{ .path = path, .headers_len = headers.len };
        @memcpy(message.headers[0..headers.len], headers);
        return message;
    }
};

pub const Tag = struct { key: []const u8, value: []const u8 };

/// Makes a pending snapshot. AWS gives it the state `error` after 60 minutes without a new block or its end.
pub const StartSnapshot = struct {
    /// In GiB.
    volume_size: u32,
    description: []const u8,
    /// With the same token, AWS answers a repeat with the snapshot that the first request made.
    client_token: []const u8,
    tags: []const Tag,

    pub const service = service_metadata;
    pub const action = "StartSnapshot";
    pub const Output = struct { snapshot_id: []const u8 };

    pub fn write_message(start: *const StartSnapshot, buffer: []u8, features: CpuFeatures) Error!Message {
        if (start.volume_size == 0 or start.volume_size > limits.ebs_volume_gib_max) return error.InvalidParameter;
        if (start.description.len > limits.ebs_description_bytes_max or start.tags.len > limits.ebs_tags_max) return error.InvalidParameter;
        if (start.client_token.len == 0 or start.client_token.len > limits.ebs_client_token_bytes_max) return error.InvalidParameter;
        var message: Message = .init("/snapshots", &.{.{ .name = "content-type", .value = "application/json" }});
        message.body = start.write_json(buffer, features) catch |reason| return switch (reason) {
            error.NoSpaceLeft => error.NoSpaceLeft,
            // A text that is not UTF-8.
            else => error.InvalidParameter,
        };
        return message;
    }

    fn write_json(start: *const StartSnapshot, buffer: []u8, features: CpuFeatures) json.TextWriter.Error![]const u8 {
        var writer: json.TextWriter = .init(buffer, .text, features);
        try writer.begin_object();
        try writer.member_unsigned("VolumeSize", start.volume_size);
        try writer.member_string("Description", start.description);
        try writer.member_string("ClientToken", start.client_token);
        try writer.member_begin_array("Tags");
        for (start.tags) |tag| {
            try writer.begin_object();
            try writer.member_string("Key", tag.key);
            try writer.member_string("Value", tag.value);
            try writer.end_object();
        }
        try writer.end_array();
        try writer.end_object();
        return writer.written();
    }

    pub fn read_output(body: []const u8, features: CpuFeatures, storage: []u8) error{ InvalidAnswer, NoSpaceLeft }!Output {
        const snapshot_id = try find_json_text(body, "SnapshotId", features, storage);
        // castor writes it into the path of the next requests.
        return if (is_snapshot_id(snapshot_id)) .{ .snapshot_id = snapshot_id } else error.InvalidAnswer;
    }
};

/// Writes one block of a pending snapshot. A second request for the same block replaces the first one.
pub const PutSnapshotBlock = struct {
    snapshot_id: []const u8,
    /// The position of the block in the volume, in blocks.
    block_index: u32,
    block_data: *const [block_bytes]u8,
    /// The SHA-256 of the block. AWS refuses a block with another one.
    checksum: Checksum,

    pub const service = service_metadata;
    pub const action = "PutSnapshotBlock";
    pub const Output = void;

    pub fn write_message(put: *const PutSnapshotBlock, buffer: []u8, features: CpuFeatures) Error!Message {
        if (!is_snapshot_id(put.snapshot_id)) return error.InvalidParameter;
        const path = try std.fmt.bufPrint(buffer, "/snapshots/{s}/blocks/{d}", .{ put.snapshot_id, put.block_index });
        var message: Message = .init(path, &.{
            .{ .name = "x-amz-checksum", .value = try write_checksum(buffer[path.len..], &put.checksum, features) },
            .{ .name = "x-amz-checksum-algorithm", .value = "SHA256" },
            .{ .name = "x-amz-data-length", .value = std.fmt.comptimePrint("{d}", .{block_bytes}) },
        });
        message.method = "PUT";
        message.body = put.block_data;
        message.has_unsigned_body = true;
        return message;
    }

    pub fn read_output(_: []const u8, _: CpuFeatures, _: []u8) error{}!void {}
};

/// Ends a pending snapshot. AWS then needs some time until the state is `completed`, and refuses each new block.
pub const CompleteSnapshot = struct {
    snapshot_id: []const u8,
    /// How many blocks have a `PutSnapshotBlock`. AWS refuses another number.
    changed_blocks_count: u32,
    /// The SHA-256 of the checksums of all these blocks, in the order of the blocks.
    checksum: Checksum,

    pub const service = service_metadata;
    pub const action = "CompleteSnapshot";
    pub const Output = void;

    pub fn write_message(complete: *const CompleteSnapshot, buffer: []u8, features: CpuFeatures) Error!Message {
        if (!is_snapshot_id(complete.snapshot_id)) return error.InvalidParameter;
        const path = try std.fmt.bufPrint(buffer, "/snapshots/completion/{s}", .{complete.snapshot_id});
        const count = try std.fmt.bufPrint(buffer[path.len..], "{d}", .{complete.changed_blocks_count});
        return .init(path, &.{
            .{ .name = "x-amz-changedblockscount", .value = count },
            .{ .name = "x-amz-checksum", .value = try write_checksum(buffer[path.len + count.len ..], &complete.checksum, features) },
            .{ .name = "x-amz-checksum-aggregation-method", .value = "LINEAR" },
            .{ .name = "x-amz-checksum-algorithm", .value = "SHA256" },
        });
    }

    pub fn read_output(_: []const u8, _: CpuFeatures, _: []u8) error{}!void {}
};

/// How many requests the service takes from an account in a region, from "Endpoints and quotas" of Amazon EBS in the AWS General
/// Reference. It takes more blocks in some regions, and it also has the limit of 1000 blocks in a second for each snapshot.
pub fn request_rate_of(comptime Operation: type) RequestRate {
    const per_second = if (Operation == PutSnapshotBlock) 1000 else 10;
    return .{ .capacity = per_second, .tokens_per_second = per_second };
}

/// Whether a client can send the operation again when it does not know if AWS did the work of the first attempt. AWS does not
/// say what a second `CompleteSnapshot` does, so the caller looks at the state of the snapshot.
pub fn is_repeatable(comptime Operation: type) bool {
    return Operation != CompleteSnapshot;
}

/// Whether the text can be in a path as it is.
fn is_snapshot_id(text: []const u8) bool {
    if (!std.mem.startsWith(u8, text, "snap-") or text.len > limits.ebs_snapshot_id_bytes_max) return false;
    for (text["snap-".len..]) |byte| if (!std.ascii.isAlphanumeric(byte)) return false;
    return true;
}

fn write_checksum(buffer: []u8, checksum: *const Checksum, features: CpuFeatures) error{NoSpaceLeft}![]const u8 {
    var encoder: base64.Encoder = undefined;
    encoder.init(.{}, features);
    defer encoder.deinit();
    return buffer[0..try encoder.encode_all(checksum, buffer)];
}

test {
    _ = @import("ebs_test.zig");
}
