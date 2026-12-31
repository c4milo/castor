//! Checks kernels, and completes the EFI programs of castor. Both are PE files. The programs get more sections, because they
//! find their input in sections of their own file. Microsoft's "PE Format" has the format.
const std = @import("std");
const oci = @import("oci");
const stdx = @import("stdx");
const Signer = @import("signature.zig").Signer;

const Writer = std.Io.Writer;

/// The first bytes of a file that castor reads to check a kernel. They have the headers and the list of the sections.
pub const header_bytes_max = 4096;

const pe32_plus = 0x20b;
const efi_application = 10;
/// The bit of the major version of a kernel that says that it takes an initramfs from the program that starts it.
/// include/linux/pe.h of Linux has the bits.
const takes_initramfs = 1;
/// A section has data that a program only reads.
const section_flags = 0x40000040;
/// Before each signature: its length, the version 2.0, and the type PKCS #7.
const signature_header_bytes = 8;

/// Where the fields of the optional header are.
const field = struct {
    const memory_alignment = 32;
    const file_alignment = 36;
    const major_image_version = 44;
    const image_size = 56;
    const headers_size = 60;
    const checksum = 64;
    const subsystem = 68;
    const directories_count = 108;
    const directories = 112;
    /// The directory of the signatures: where they start in the file, and their bytes.
    const signatures = directories + 4 * 8;
    const end = signatures + 8;
};

/// Where the fields of the header of a section are.
const section_field = struct {
    const memory_size = 8;
    const address = 12;
    const file_size = 16;
    const file_offset = 20;
    const flags = 36;
    const end = 40;
};

pub const Problem = enum { compressed, no_efi_stub, other_architecture, no_initramfs, incomplete };

/// Tells from the first bytes of a file whether it is a kernel that castor can start. Null when it is one. `size` is that
/// of the whole file.
pub fn check_kernel(start: []const u8, size: u64, architecture: oci.Architecture) ?Problem {
    if (std.mem.startsWith(u8, start, "\x1f\x8b")) return .compressed;
    const headers = Headers.parse(start) catch return .no_efi_stub;
    if (headers.read_optional(u16, start, field.subsystem) != efi_application) return .no_efi_stub;
    const machine: u16 = switch (architecture) {
        .amd64 => 0x8664,
        .arm64 => 0xaa64,
    };
    if (read(u16, start, headers.coff) != machine) return .other_architecture;
    if (headers.read_optional(u16, start, field.major_image_version) & takes_initramfs == 0) return .no_initramfs;
    return if (headers.end_of_file(start) > size) .incomplete else null;
}

pub const Section = struct {
    /// At most 8 bytes.
    name: []const u8,
    /// In bytes.
    size: u32,
};

pub const Error = error{
    /// The file is no EFI program, or castor cannot add a section to it.
    InvalidProgram,
};

/// Where the parts of the headers start in a file.
const Headers = struct {
    coff: usize,
    optional: usize,
    sections: usize,
    section_count: u16,
    /// Of all the headers together.
    size: u32,
    file_alignment: u32,
    memory_alignment: u32,

    /// `bytes` can be the start of a file.
    fn parse(bytes: []const u8) Error!Headers {
        if (bytes.len < 0x40 or !std.mem.startsWith(u8, bytes, "MZ")) return error.InvalidProgram;
        const signature = read(u32, bytes, 0x3c);
        const coff = @as(usize, signature) + 4;
        const optional = coff + 20;
        if (bytes.len < optional + field.end) return error.InvalidProgram;
        if (!std.mem.eql(u8, bytes[signature..][0..4], "PE\x00\x00") or read(u16, bytes, optional) != pe32_plus) return error.InvalidProgram;
        const headers: Headers = .{
            .coff = coff,
            .optional = optional,
            .sections = optional + read(u16, bytes, coff + 16),
            .section_count = read(u16, bytes, coff + 2),
            .size = read(u32, bytes, optional + field.headers_size),
            .file_alignment = read(u32, bytes, optional + field.file_alignment),
            .memory_alignment = read(u32, bytes, optional + field.memory_alignment),
        };
        const has_directories = headers.sections >= optional + field.end and read(u32, bytes, optional + field.directories_count) >= 5;
        const has_sections = headers.end_of_sections() <= @min(headers.size, bytes.len);
        const has_alignments = is_power_of_two(headers.file_alignment) and is_power_of_two(headers.memory_alignment);
        return if (has_directories and has_sections and has_alignments) headers else error.InvalidProgram;
    }

    /// Of the list of the sections.
    fn end_of_sections(headers: Headers) usize {
        return headers.sections + section_field.end * @as(usize, headers.section_count);
    }

    fn read_optional(headers: Headers, comptime Int: type, bytes: []const u8, offset: usize) Int {
        return read(Int, bytes, headers.optional + offset);
    }

    /// The least size of the file: its headers, its sections and its signatures.
    fn end_of_file(headers: Headers, bytes: []const u8) u64 {
        const signatures = headers.optional + field.signatures;
        var end = @max(headers.size, @as(u64, read(u32, bytes, signatures)) + read(u32, bytes, signatures + 4));
        for (0..headers.section_count) |index| {
            const section = bytes[headers.sections + index * section_field.end ..][0..section_field.end];
            end = @max(end, @as(u64, read(u32, section, section_field.file_offset)) + read(u32, section, section_field.file_size));
        }
        return end;
    }
};

/// `std.math.isPowerOfTwo` does not take a zero.
fn is_power_of_two(number: u32) bool {
    return @popCount(number) == 1;
}

/// A program of castor with more sections, and with a signature when it has a signer.
pub const Program = struct {
    crypto: stdx.crypto.Context,
    signer: ?Signer,
    /// The file without its headers.
    body: []const u8,
    headers: Headers,
    /// The new headers, for `headers.size` bytes.
    header_memory: [header_bytes_max]u8,
    /// Where the signature starts, or the end of the file without one.
    signature_offset: u32,
    /// Of the whole file.
    size: u32,

    /// Plans the file. The caller writes the sections later, in the same order. `file` has no signature, and must stay in
    /// memory until then.
    pub fn init(crypto: stdx.crypto.Context, signer: ?Signer, file: []const u8, sections: []const Section) Error!Program {
        const headers: Headers = try .parse(file);
        if (headers.size > header_bytes_max or headers.end_of_file(file) > file.len) return error.InvalidProgram;
        var program: Program = .{ .crypto = crypto, .signer = signer, .body = file[headers.size..], .headers = headers, .header_memory = undefined, .signature_offset = undefined, .size = undefined };
        const header = program.header_memory[0..headers.size];
        @memcpy(header, file[0..headers.size]);
        const end = try add_sections(header, headers, @intCast(file.len), sections);
        program.signature_offset = std.mem.alignForward(u32, end, 8);
        const signature_bytes: u32 = if (signer) |present| @intCast(std.mem.alignForward(usize, signature_header_bytes + present.signature_bytes(), 8)) else 0;
        program.size = program.signature_offset + signature_bytes;
        write_int(u32, header, headers.optional + field.checksum, 0); // firmware does not read it
        write_int(u32, header, headers.optional + field.signatures, if (signer == null) 0 else program.signature_offset);
        write_int(u32, header, headers.optional + field.signatures + 4, signature_bytes);
        return program;
    }

    /// Writes the file up to the first new section. After it, write each section to `stream.writer()` and call
    /// `stream.end_section`, and then call `stream.end`. The result must not move.
    pub fn start(program: *const Program, stream: *Stream, out: *Writer, buffer: []u8) Writer.Error!void {
        stream.* = .{ .program = program, .out = out, .blob = .init(program.crypto, out, buffer) };
        const headers = program.headers;
        const header = program.header_memory[0..headers.size];
        // The digest leaves out the checksum and the directory of the signatures, because they change with the signature.
        const checksum = headers.optional + field.checksum;
        const signatures = headers.optional + field.signatures;
        const hasher = &stream.blob.hashed.hasher;
        hasher.update(header[0..checksum]);
        hasher.update(header[checksum + 4 .. signatures]);
        hasher.update(header[signatures + 8 ..]);
        try out.writeAll(header);
        try stream.writer().writeAll(program.body);
        stream.written = headers.size + @as(u32, @intCast(program.body.len));
        try stream.fill(headers.file_alignment);
    }
};

/// Writes a program, and hashes it on the way.
pub const Stream = struct {
    program: *const Program,
    out: *Writer,
    blob: oci.BlobWriter,
    written: u32 = 0,

    pub fn writer(stream: *Stream) *Writer {
        return &stream.blob.hashed.writer;
    }

    /// Fills the space up to the next section. `size` is that of the section that ends.
    pub fn end_section(stream: *Stream, size: u32) Writer.Error!void {
        stream.written += size;
        try stream.fill(stream.program.headers.file_alignment);
    }

    /// Writes the signature, if the program has one.
    pub fn end(stream: *Stream) (Writer.Error || error{SigningFailed})!void {
        const program = stream.program;
        try stream.fill(8);
        std.debug.assert(stream.written == program.signature_offset);
        const digest = (try stream.blob.finish()).digest.bytes;
        const signer = program.signer orelse return;
        const signature = try signer.sign(&digest);
        const length = signature_header_bytes + signature.len;
        try stream.out.writeInt(u32, @intCast(length), .little);
        try stream.out.writeAll(&.{ 0x00, 0x02, 0x02, 0x00 });
        try stream.out.writeAll(signature);
        try stream.out.splatByteAll(0, program.size - program.signature_offset - length);
    }

    fn fill(stream: *Stream, alignment: u32) Writer.Error!void {
        const next = std.mem.alignForward(u32, stream.written, alignment);
        try stream.writer().splatByteAll(0, next - stream.written);
        stream.written = next;
    }
};

/// Adds the sections after the last byte of the file, and returns the new end of the file.
fn add_sections(header: []u8, headers: Headers, file_end: u32, sections: []const Section) Error!u32 {
    if (headers.end_of_sections() + section_field.end * sections.len > header.len) return error.InvalidProgram;
    var end = std.mem.alignForward(u32, file_end, headers.file_alignment);
    var address = std.mem.alignForward(u32, headers.read_optional(u32, header, field.image_size), headers.memory_alignment);
    for (sections, 0..) |section, index| {
        const entry = header[headers.end_of_sections() + index * section_field.end ..][0..section_field.end];
        const size = std.mem.alignForward(u32, section.size, headers.file_alignment);
        @memset(entry, 0);
        @memcpy(entry[0..section.name.len], section.name);
        write_int(u32, entry, section_field.memory_size, section.size);
        write_int(u32, entry, section_field.address, address);
        write_int(u32, entry, section_field.file_size, size);
        write_int(u32, entry, section_field.file_offset, end);
        write_int(u32, entry, section_field.flags, section_flags);
        end += size;
        address += std.mem.alignForward(u32, section.size, headers.memory_alignment);
    }
    write_int(u16, header, headers.coff + 2, headers.section_count + @as(u16, @intCast(sections.len)));
    write_int(u32, header, headers.optional + field.image_size, address);
    return end;
}

fn read(comptime Int: type, bytes: []const u8, offset: usize) Int {
    return std.mem.readInt(Int, bytes[offset..][0..@sizeOf(Int)], .little);
}

fn write_int(comptime Int: type, bytes: []u8, offset: usize, value: Int) void {
    std.mem.writeInt(Int, bytes[offset..][0..@sizeOf(Int)], value, .little);
}

/// A small EFI program for tests. It has one section and no code.
pub fn test_program(architecture: oci.Architecture) [1024]u8 {
    var file: [1024]u8 = @splat(0);
    file[0..2].* = "MZ".*;
    write_int(u32, &file, 0x3c, 0x40);
    file[0x40..0x44].* = "PE\x00\x00".*;
    write_int(u16, &file, 0x44, if (architecture == .amd64) 0x8664 else 0xaa64);
    write_int(u16, &file, 0x46, 1);
    write_int(u16, &file, 0x54, 240);
    const optional = file[test_optional..];
    write_int(u16, optional, 0, pe32_plus);
    write_int(u32, optional, field.memory_alignment, 4096);
    write_int(u32, optional, field.file_alignment, 512);
    write_int(u16, optional, field.major_image_version, 3);
    write_int(u32, optional, field.image_size, 8192);
    write_int(u32, optional, field.headers_size, 512);
    write_int(u16, optional, field.subsystem, efi_application);
    write_int(u32, optional, field.directories_count, 16);
    return file;
}

/// Where the optional header of `test_program` starts.
const test_optional = 0x58;

const testing = std.testing;

test "the kernels that castor can start" {
    const expect = testing.expectEqual;
    var kernel = test_program(.arm64);
    try expect(null, check_kernel(&kernel, kernel.len, .arm64));
    try expect(.other_architecture, check_kernel(&kernel, kernel.len, .amd64));
    write_int(u16, &kernel, test_optional + field.major_image_version, 0);
    try expect(.no_initramfs, check_kernel(&kernel, kernel.len, .arm64));
    write_int(u16, &kernel, test_optional + field.subsystem, 3);
    try expect(.no_efi_stub, check_kernel(&kernel, kernel.len, .arm64));
    try expect(.compressed, check_kernel("\x1f\x8b\x08", 3, .arm64));
}

test "the size of a kernel" {
    const expect = testing.expectEqual;
    // Linux for arm64 puts its first section at 64 KiB, and calls all before it headers.
    var kernel = test_program(.arm64);
    write_int(u32, &kernel, test_optional + field.headers_size, 64 << 10);
    try expect(null, check_kernel(&kernel, 64 << 10, .arm64));
    try expect(.incomplete, check_kernel(&kernel, (64 << 10) - 1, .arm64));

    kernel = test_program(.arm64);
    const section = kernel[test_optional + 240 ..];
    write_int(u32, section, section_field.file_offset, 1 << 20);
    write_int(u32, section, section_field.file_size, 512);
    try expect(null, check_kernel(&kernel, (1 << 20) + 512, .arm64));
    try expect(.incomplete, check_kernel(&kernel, 1 << 20, .arm64));

    kernel = test_program(.arm64);
    write_int(u32, &kernel, test_optional + field.signatures, 1 << 20);
    write_int(u32, &kernel, test_optional + field.signatures + 4, 8);
    try expect(.incomplete, check_kernel(&kernel, 1 << 20, .arm64));
}

test "a broken header is an error, and never a read outside the file" {
    const kernel = test_program(.amd64);
    const crypto = oci.test_crypto();
    for ([_]usize{ field.memory_alignment, field.file_alignment }) |offset| {
        var broken = kernel;
        write_int(u32, &broken, test_optional + offset, 0);
        try testing.expectEqual(.no_efi_stub, check_kernel(&broken, broken.len, .amd64));
        try testing.expectError(error.InvalidProgram, Program.init(crypto, null, &broken, &.{}));
    }
    for (0..512) |length| _ = check_kernel(kernel[0..length], kernel.len, .amd64);
    for (0..512) |offset| {
        var broken = kernel;
        broken[offset] = 0xff;
        _ = check_kernel(&broken, broken.len, .amd64);
    }
}
