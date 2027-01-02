//! The files that the tests of ISO images, disk images and AMIs give to castor in place of a disk.
const std = @import("std");
const boot = @import("boot");
const castor = @import("castor");
const oci = @import("oci");

/// Gives the files by their names: a kernel for arm64, for amd64 or of an old version for `kernel` with 0, 1 or 2 more
/// characters, and the texts of `certificates` and `uefi_files`.
pub const Reader = struct {
    layer_size: u64 = 1024,
    kernel_size: u64 = 1024,
    /// A name in the root file systems of the images that a system for boot needs.
    reserved_name: ?[]const u8 = null,
    /// What the disk images hold, in place of their bytes.
    disk_byte: u8 = 0,
    /// Why castor cannot read the whole kernel, after it read the start.
    kernel_refusal: ?castor.FileReader.Refusal = null,
    disk_refusal: ?castor.FileReader.Refusal = null,
    /// Why castor cannot hash an ISO image.
    iso_refusal: ?castor.FileReader.Refusal = null,
    /// Whether each file with keys for Secure Boot has the text of another one.
    has_other_uefi_data: bool = false,
    /// How often castor hashed a disk image.
    disk_hashes: usize = 0,
    /// How often castor hashed an ISO image.
    iso_hashes: usize = 0,
    memory: [uefi_text_max + 4]u8 = undefined,

    pub fn file_reader(reader: *Reader) castor.FileReader {
        return .{ .context = reader, .read_program = read_program, .hash_layer = hash_layer, .read_start = read_start, .hash_file = hash_file, .hash_disk = hash_disk, .hash_iso = hash_iso, .crypto = oci.test_crypto() };
    }

    fn read_program(_: ?*anyopaque, _: castor.ImageContent, path: []const u8) castor.FileReader.Program {
        return .{ .file = .{ .path = path, .header = &program_header } };
    }

    fn hash_layer(context: ?*anyopaque, _: castor.ImageContent) castor.FileReader.ImageLayer {
        const reader: *const Reader = @ptrCast(@alignCast(context.?));
        return .{ .layer = .{ .descriptor = .{ .digest = .{ .bytes = @splat(0) }, .size = reader.layer_size }, .reserved_name = reader.reserved_name } };
    }

    fn hash_file(context: ?*anyopaque, path: []const u8) castor.FileReader.Layer {
        const reader: *const Reader = @ptrCast(@alignCast(context.?));
        if (reader.kernel_refusal) |refusal| return .{ .refused = refusal };
        return .{ .descriptor = .of(oci.test_crypto(), path) };
    }

    fn hash_disk(context: ?*anyopaque, disk: *const castor.Disk) castor.FileReader.Layer {
        const reader: *Reader = @ptrCast(@alignCast(context.?));
        reader.disk_hashes += 1;
        if (reader.disk_refusal) |refusal| return .{ .refused = refusal };
        const text = [_]u8{ reader.disk_byte, disk.declaration.name[0] };
        return .{ .descriptor = .of(oci.test_crypto(), &text) };
    }

    fn hash_iso(context: ?*anyopaque, iso: *const castor.Iso) castor.FileReader.Layer {
        const reader: *Reader = @ptrCast(@alignCast(context.?));
        reader.iso_hashes += 1;
        if (reader.iso_refusal) |refusal| return .{ .refused = refusal };
        return .{ .descriptor = .of(oci.test_crypto(), iso.declaration.name) };
    }

    fn read_start(context: ?*anyopaque, path: []const u8, bytes_max: usize) castor.FileReader.Start {
        const reader: *Reader = @ptrCast(@alignCast(context.?));
        var size: u64 = undefined;
        const source: []const u8 = if (std.mem.startsWith(u8, path, "kernel")) blk: {
            size = reader.kernel_size;
            break :blk switch (path["kernel".len..].len) {
                0 => &test_kernel(.arm64, true),
                1 => &test_kernel(.amd64, true),
                else => &test_kernel(.arm64, false),
            };
        } else if (certificates.get(path) orelse uefi_files.get(if (reader.has_other_uefi_data) "other_uefi" else path)) |text| text else return .{ .refused = .{ .path = path, .reason = "there is no such file" } };
        const length = @min(source.len, bytes_max);
        @memcpy(reader.memory[0..length], source[0..length]);
        if (!std.mem.startsWith(u8, path, "kernel")) size = source.len;
        return .{ .file = .{ .path = path, .bytes = reader.memory[0..length], .size = size } };
    }
};

/// Runs `source`, and checks the message of its mistake.
pub fn expect_failure(source: []const u8, reader: *Reader, expected: []const u8) !void {
    var configuration: castor.Configuration = undefined;
    try configuration.init(std.testing.allocator, .{ .file_reader = reader.file_reader(), .needs_project = false });
    defer configuration.deinit(std.testing.allocator);
    if (configuration.run("a.star", source)) |_| {
        std.debug.print("no failure for: {s}\n", .{source});
        return error.TestExpectedFailure;
    } else |_| {}
    try std.testing.expectEqualStrings(expected, configuration.evaluator.failure.message());
}

const certificates: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "certificate", boot.Certificate.test_certificate },
    // In the middle of the modulus.
    .{ "other_certificate", change_certificate("BMYsvrdp", "AMYsvrdp") },
    .{ "small_certificate", small_certificate },
    .{ "uneven_certificate", uneven_certificate },
    // The public exponent is 65539.
    .{ "exponent_certificate", change_certificate("wIDAQABo", "wIDAQADo") },
    // The null after the name of the algorithm is another value.
    .{ "wrong_certificate", change_certificate("w0BAQEFA", "w0BAQEEA") },
    .{ "text", "some text" },
    .{ "gzip", "\x1f\x8b" },
});

const uefi_text_max = castor.limits.uefi_data_characters_max;

/// Files with the keys for Secure Boot.
const uefi_files: std.StaticStringMap([]const u8) = .initComptime(.{
    .{ "uefi", "QU1aTg==" },
    // An editor added a line break.
    .{ "uefi_line", "QU1aTg==\r\n" },
    .{ "other_uefi", "QU1aTw==" },
    .{ "uefi_binary", "AMZNUEFI" ++ "\x00\x01\x02\x03" },
    .{ "uefi_short", "QU1aT" },
    .{ "uefi_empty", "\n" },
    .{ "uefi_padding", "====" },
    .{ "uefi_middle", "QU=aTg==" },
    .{ "uefi_longest", &@as([uefi_text_max]u8, @splat('A')) },
    .{ "uefi_long", &@as([uefi_text_max + 4]u8, @splat('A')) },
});

/// It has an RSA key of 1024 bits.
const small_certificate =
    \\-----BEGIN CERTIFICATE-----
    \\MIIB6TCCAVKgAwIBAgIUO5bKv5fDClItnI2IJCYZErnzvHYwDQYJKoZIhvcNAQEL
    \\BQAwFjEUMBIGA1UEAwwLY2FzdG9yIHRlc3QwIBcNMjYxMjMxMTUwMzQ4WhgPMjEy
    \\NjEyMDcxNTAzNDhaMBYxFDASBgNVBAMMC2Nhc3RvciB0ZXN0MIGfMA0GCSqGSIb3
    \\DQEBAQUAA4GNADCBiQKBgQDrR0qGeAK9BL6sgpp3SePqALMPP+dI1m4qisKT8IYB
    \\vcRKbY153saiBHIc7Zn+Xt4KS3A0JdKZsyZRt7vDeQvBXH7KdcziKRcmGR1HB65L
    \\gUh9410jIsZf6hAYa9BzO2a9QnshC2WgytMjO3NxXK/8pKJAIrp6M526w2q161yD
    \\1QIDAQABozIwMDAdBgNVHQ4EFgQUYqYMMpMi3kIDvlNO/O9OBuFOLEIwDwYDVR0T
    \\AQH/BAUwAwEB/zANBgkqhkiG9w0BAQsFAAOBgQClL6hdokIQfyan/LHA3eqRA4ce
    \\xc6WZfAI79McGTZThBCZ6XzvcZJr1aU+SUmXi0KURDe0UvxAcNBZCyPUeASDlGVG
    \\eau+eH+os6IjyLbqb4yvJz8KPILz6SH/DpQpDQoJMaz1cehdjNt2yqrZ458drGgx
    \\tl/z8HbjF/a/uvW6zw==
    \\-----END CERTIFICATE-----
;

/// It has an RSA key of 3000 bits.
const uneven_certificate =
    \\-----BEGIN CERTIFICATE-----
    \\MIID3DCCAk2gAwIBAgIUOE1W0CCkPOTgwTNzHt745MT7MHwwDQYJKoZIhvcNAQEL
    \\BQAwFjEUMBIGA1UEAwwLY2FzdG9yIHRlc3QwIBcNMjYxMjMxMTYwMzU0WhgPMjEy
    \\NjEyMDcxNjAzNTRaMBYxFDASBgNVBAMMC2Nhc3RvciB0ZXN0MIIBmTANBgkqhkiG
    \\9w0BAQEFAAOCAYYAMIIBgQKCAXgAy4VcRX/K81+b6gHGfWwGiBw24pD6pNc1Iza5
    \\yDcCkDTeqDw5yH8N/fLNKwx3g5ACYY6RkaUYU+i6zWv4FyXwP71/7/VB+ZXiQ3l9
    \\2SYih3Eb4r7EiTePv8obb3K7eVIXt0YUMLg2XumF+iiRqGdWqbMj5od9fSM4skMJ
    \\FKFhZvw/WW5J0OhRHV75saut+UKQrzu5ypONwxB2G3FnRf4d8iRnnfCQlj4ErJem
    \\LRIfBc1+ViUocRUiW2sCpRTQ25SOFP8Tfavo9DpXzezs++LEBdEhLyQ7oaZ4ueCa
    \\8JDRs3ZGgM4DGvDdAoOKdlYfpEQ7i9VlXTBeDtU3PH9dT0GG7mpHJeXsHT5++tXZ
    \\tZA1wi1FQtGRvxe3qVTjuoHoWlec2bsFa9vtV7IsoFyuBzKx7mNv9vhtUSnUSjMP
    \\KW4iqjUV7gUwzB9pMEBLO5p7qfD7CnxUkHoOw9NQsrEMKdaFfgpoe27m8df/H6dU
    \\nOOcHT403sNzTw3JAgMBAAGjMjAwMB0GA1UdDgQWBBTT2Sg52Bg78wG34oCujYV4
    \\SCvsvzAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3DQEBCwUAA4IBeAB/n5OWLFHu
    \\78Kgq0ckYW2llrsGNsZObc7Xn8qcftO6GdxaoeUR0c4q6r/S7SPjhv/MGiYoGqFm
    \\3gR71st2s8qSip8PjObrRJhWerj5dBkH60WPUT60M0etFzcZ6kX/vWJE4cAAvnhz
    \\QxILCY/cevyLTsOtMQ51GgA2cJtEBZEC2frVnco/TUDyWGqD3BimfKLZp/uVHWfB
    \\j8DETlASIA6E2OKo+54zMJ/2/8jZOKmSMzxM4E5DToKqHsuIIkZtklbVyonrJbAG
    \\sfJaFSyK+8JKRACHDsYcqwb54XBVE/mCZdUxMUwZ+cPtIEZLDY8rZcRqUF8BO28o
    \\6eN3lD+mEuq00Zj7PfjJ/Y87fx1J2Jb5a+KhhuxLPLnUG1BF1LgRBOvqagudt25G
    \\qbPYoEWFxXI9HvGImsdYgj+U2sdfKJ344ZR9doSE8XTfHyok0xHBObNw8yZUqrhB
    \\hhImvMhmeQQiaIoj24nt9n9+PfIlM/bwKcjhog8UNRE=
    \\-----END CERTIFICATE-----
;

/// The certificate of the tests with `new` in place of `old`, which has the same length.
fn change_certificate(comptime old: []const u8, comptime new: []const u8) []const u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var text = boot.Certificate.test_certificate.*;
        text[std.mem.find(u8, &text, old).?..][0..old.len].* = new[0..old.len].*;
        const result = text;
        return &result;
    }
}

/// `is_new` is false for a kernel that cannot get an initramfs from castor.
fn test_kernel(architecture: oci.Architecture, is_new: bool) [1024]u8 {
    var kernel = boot.pe.test_program(architecture);
    // The major image version of the optional header.
    if (!is_new) kernel[0x58 + 44] = 0;
    return kernel;
}

const program_header = oci.executable.elf_header(.AARCH64);
