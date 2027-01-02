//! Reads the root certificates that castor trusts: those of the file in AWS_CA_BUNDLE, or else those of this computer.
const std = @import("std");
const builtin = @import("builtin");
const castor = @import("castor");
const colibri = @import("colibri");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const limits = castor.limits;

pub const Anchor = colibri.tls.Anchor;

/// The AWS CLI and the AWS SDKs read this variable too.
pub const variable = "AWS_CA_BUNDLE";

/// Where the systems keep the roots, one PEM file each. castor takes the first one that exists.
const system_paths: []const []const u8 = switch (builtin.os.tag) {
    .macos => &.{"/etc/ssl/cert.pem"},
    else => &.{
        "/etc/ssl/certs/ca-certificates.crt", // Debian, Ubuntu, Arch and Gentoo.
        "/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem", // Fedora, RHEL and Amazon Linux.
        "/etc/ssl/ca-bundle.pem", // openSUSE.
        "/etc/ssl/cert.pem", // Alpine.
    },
};

pub const Error = error{
    /// castor cannot read the file in AWS_CA_BUNDLE.
    CaBundleUnreadable,
    /// The file in AWS_CA_BUNDLE is not one of certificates, or has too many.
    CaBundleInvalid,
    /// This computer has no file with roots that castor can use.
    NoRootCertificates,
    OutOfMemory,
    Canceled,
};

/// The roots and their memory are in `arena`. An empty variable is the same as none, as for the AWS CLI.
pub fn read(arena: Allocator, io: Io, variables: *const std.process.Environ.Map) Error![]const Anchor {
    const path = variables.get(variable) orelse "";
    if (path.len == 0) return read_system(arena, io, system_paths);
    const text = read_file(arena, io, path) catch |err| return switch (err) {
        error.OutOfMemory, error.Canceled => |one| one,
        error.StreamTooLong => error.CaBundleInvalid,
        else => error.CaBundleUnreadable,
    };
    return parse(arena, text) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else error.CaBundleInvalid;
}

fn read_system(arena: Allocator, io: Io, paths: []const []const u8) Error![]const Anchor {
    for (paths) |path| {
        const text = read_file(arena, io, path) catch |err| switch (err) {
            error.OutOfMemory, error.Canceled => |one| return one,
            error.FileNotFound => continue,
            else => return error.NoRootCertificates,
        };
        return parse(arena, text) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else error.NoRootCertificates;
    }
    return error.NoRootCertificates;
}

fn read_file(arena: Allocator, io: Io, path: []const u8) ![]const u8 {
    return Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(limits.root_certificates_file_bytes_max + 1));
}

fn parse(arena: Allocator, text: []const u8) error{ OutOfMemory, Invalid }![]const Anchor {
    // The PEM text of a certificate is longer than its DER bytes.
    const der = try arena.alloc(u8, text.len);
    const space = try arena.alloc(Anchor, limits.root_certificates_max);
    return colibri.tls.pem.anchors(text, der, space) catch error.Invalid;
}

const testing = std.testing;
const root = @embedFile("test_tls/root.pem");

fn expect_bundle(expected: Error!usize, path: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var variables: std.process.Environ.Map = .init(testing.allocator);
    defer variables.deinit();
    try variables.put(variable, path);
    const count = expected catch |err| return testing.expectError(err, read(arena.allocator(), testing.io, &variables));
    try testing.expectEqual(count, (try read(arena.allocator(), testing.io, &variables)).len);
}

test "the file in AWS_CA_BUNDLE" {
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const base = buffer[0..try folder.dir.realPath(testing.io, &buffer)];
    for ([_]struct { []const u8, Error!usize }{
        .{ root, 1 },
        .{ "# our proxy\n" ++ root ++ "\n# and another one\n" ++ @embedFile("test_tls/other_root.pem"), 2 },
        .{ "", error.CaBundleInvalid },
        .{ "not a certificate", error.CaBundleInvalid },
        .{ root[0 .. root.len / 2], error.CaBundleInvalid },
        // castor refuses a file that also has a private key.
        .{ root ++ @embedFile("test_tls/key.pem"), error.CaBundleInvalid },
        .{ root ** (limits.root_certificates_max + 1), error.CaBundleInvalid },
    }) |case| {
        try folder.dir.writeFile(testing.io, .{ .sub_path = "roots.pem", .data = case[0] });
        const path = try std.fs.path.join(testing.allocator, &.{ base, "roots.pem" });
        defer testing.allocator.free(path);
        try expect_bundle(case[1], path);
    }
    try expect_bundle(error.CaBundleUnreadable, "/there/is/no/such/file.pem");
}

test "the roots of a system are in the first file that exists" {
    var folder = testing.tmpDir(.{});
    defer folder.cleanup();
    try folder.dir.writeFile(testing.io, .{ .sub_path = "roots.pem", .data = root });
    try folder.dir.writeFile(testing.io, .{ .sub_path = "empty.pem", .data = "" });
    var buffer: [Io.Dir.max_path_bytes]u8 = undefined;
    const base = buffer[0..try folder.dir.realPath(testing.io, &buffer)];
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const roots = try std.fs.path.join(arena.allocator(), &.{ base, "roots.pem" });
    const empty = try std.fs.path.join(arena.allocator(), &.{ base, "empty.pem" });
    try testing.expectEqual(1, (try read_system(arena.allocator(), testing.io, &.{ "/there/is/no/such/file.pem", roots, empty })).len);
    try testing.expectError(error.NoRootCertificates, read_system(arena.allocator(), testing.io, &.{ empty, roots }));
    try testing.expectError(error.NoRootCertificates, read_system(arena.allocator(), testing.io, &.{"/there/is/no/such/file.pem"}));
}
