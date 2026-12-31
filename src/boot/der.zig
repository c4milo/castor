//! Reads and writes DER, the encoding of certificates, keys and signatures, and reads PEM, the text form of a DER value.
const std = @import("std");

pub const Error = error{InvalidDer};

pub const Tag = enum(u8) {
    integer = 0x02,
    bit_string = 0x03,
    octet_string = 0x04,
    object_identifier = 0x06,
    sequence = 0x30,
    set = 0x31,
    /// The field 0 of a structure.
    field_0 = 0xa0,
    _,
};

/// A value with its tag and its length.
pub const Element = struct {
    tag: Tag,
    content: []const u8,
    /// All the bytes, also those of the tag and the length.
    bytes: []const u8,
};

/// Reads the values of a list, one after the other.
pub const Reader = struct {
    rest: []const u8,

    pub fn next(reader: *Reader) Error!Element {
        const bytes = reader.rest;
        if (bytes.len < 2) return error.InvalidDer;
        const length_bytes: usize = if (bytes[1] < 0x80) 0 else bytes[1] & 0x7f;
        // A length of 4 bytes is enough for each file that castor reads.
        if (length_bytes > 4 or bytes.len < 2 + length_bytes or bytes[1] == 0x80) return error.InvalidDer;
        const length = if (length_bytes == 0) bytes[1] else std.mem.readVarInt(u32, bytes[2..][0..length_bytes], .big);
        const start = 2 + length_bytes;
        // DER has one form for each length, the shortest one.
        if (length_bytes > 0 and (length < 0x80 or bytes[2] == 0)) return error.InvalidDer;
        if (length > bytes.len - start) return error.InvalidDer;
        reader.rest = bytes[start + length ..];
        return .{ .tag = @enumFromInt(bytes[0]), .content = bytes[start..][0..length], .bytes = bytes[0 .. start + length] };
    }

    pub fn expect(reader: *Reader, tag: Tag) Error!Element {
        const element = try reader.next();
        return if (element.tag == tag) element else error.InvalidDer;
    }

    /// Reads a value that has a list, and returns the reader of that list.
    pub fn enter(reader: *Reader, tag: Tag) Error!Reader {
        return .{ .rest = (try reader.expect(tag)).content };
    }

    /// Reads a number that is not negative. The result has no zeros at its start.
    pub fn unsigned(reader: *Reader) Error![]const u8 {
        const content = (try reader.expect(.integer)).content;
        if (content.len == 0 or content[0] >= 0x80) return error.InvalidDer;
        if (content[0] != 0) return content;
        // A zero is there only when the next byte would make the number negative.
        return if (content.len > 1 and content[1] >= 0x80) content[1..] else error.InvalidDer;
    }
};

/// Writes values from the last one to the first, because the length of a value comes before its content.
pub const Writer = struct {
    memory: []u8,
    /// Where the written bytes start.
    start: usize,

    /// The memory must have space for all the values. The caller knows their sizes.
    pub fn init(memory: []u8) Writer {
        return .{ .memory = memory, .start = memory.len };
    }

    pub fn written(writer: *const Writer) []const u8 {
        return writer.memory[writer.start..];
    }

    pub fn prepend(writer: *Writer, bytes: []const u8) void {
        writer.start -= bytes.len;
        @memcpy(writer.memory[writer.start..][0..bytes.len], bytes);
    }

    /// Puts all bytes from the start to `end` into one value. `end` is an earlier `start`.
    pub fn wrap(writer: *Writer, tag: Tag, end: usize) void {
        const length = end - writer.start;
        var bytes: [5]u8 = undefined;
        std.mem.writeInt(u32, bytes[1..5], @intCast(length), .big);
        const first = std.mem.findNone(u8, bytes[1..4], "\x00") orelse 3;
        if (length < 0x80) {
            writer.prepend(bytes[4..5]);
        } else {
            bytes[first] = @intCast(0x80 | (4 - first));
            writer.prepend(bytes[first..5]);
        }
        writer.prepend(&.{@intFromEnum(tag)});
    }

    pub fn element(writer: *Writer, tag: Tag, content: []const u8) void {
        const end = writer.start;
        writer.prepend(content);
        writer.wrap(tag, end);
    }
};

/// Decodes the first certificate of a PEM file. The result is in `memory`, which is as long as the text.
pub fn decode_pem(text: []const u8, memory: []u8) Error![]const u8 {
    const after = std.mem.cut(u8, text, "-----BEGIN CERTIFICATE-----") orelse return error.InvalidDer;
    const block = std.mem.cut(u8, after[1], "-----END CERTIFICATE-----") orelse return error.InvalidDer;
    const decoder = std.base64.standard.decoderWithIgnore(" \t\r\n");
    const length = decoder.decode(memory, block[0]) catch return error.InvalidDer;
    return memory[0..length];
}

const testing = std.testing;

test "a value that says more than it has" {
    for ([_][]const u8{ "", "\x30", "\x30\x01", "\x30\x81", "\x30\x81\x01\x00", "\x30\x82\x00\x01\x00", "\x30\x82\x01", "\x30\x80\x00\x00", "\x30\x84\xff\xff\xff\xff", "\x30\x85\x00\x00\x00\x00\x00" }) |bytes| {
        var reader: Reader = .{ .rest = bytes };
        try testing.expectError(error.InvalidDer, reader.next());
    }
}

test "the writer and the reader agree" {
    var memory: [70_100]u8 = undefined;
    const content = [_]u8{7} ** 70_000;
    for ([_]usize{ 0, 1, 127, 128, 255, 256, 65_535, 65_536, 70_000 }) |length| {
        var writer: Writer = .init(&memory);
        writer.element(.octet_string, content[0..length]);
        writer.wrap(.sequence, memory.len);
        var outer: Reader = .{ .rest = writer.written() };
        var inner = try outer.enter(.sequence);
        try testing.expectEqualSlices(u8, content[0..length], (try inner.expect(.octet_string)).content);
        try testing.expectEqual(0, inner.rest.len + outer.rest.len);
    }
}

test "a PEM block" {
    var memory: [100]u8 = undefined;
    const start = "-----BEGIN CERTIFICATE-----";
    const end = "-----END CERTIFICATE-----";
    try testing.expectEqualStrings("castor", try decode_pem("a\n" ++ start ++ "\r\nY2Fz\r\ndG9y\r\n" ++ end ++ "\n", &memory));
    for ([_][]const u8{ "castor", start ++ "\nY2Fz", start ++ "\n!\n" ++ end }) |text| try testing.expectError(error.InvalidDer, decode_pem(text, &memory));
}
