//! Writes the parts of an OCI image that are not files: its configuration, its manifest, and the files that name them in
//! an image layout. The image has one layer. This library does no I/O.
//!
//! The specification is https://github.com/opencontainers/image-spec/tree/v1.1.1. An image is a set of blobs. A
//! descriptor names a blob by the SHA-256 digest of its bytes. The digest of the manifest is the digest of the image.
//! No blob holds a time, so the same input always gives the same digest.
const std = @import("std");
const stdx = @import("stdx");

const Context = stdx.crypto.Context;
const json = stdx.encoding.json;
const Sha256 = stdx.crypto.hash.Sha256;

pub const executable = @import("executable.zig");
pub const tar = @import("tar.zig");

/// The names that Go gives the processors, which OCI uses.
pub const Architecture = enum { amd64, arm64 };

/// The SHA-256 digest of a blob.
pub const Digest = struct {
    bytes: [stdx.crypto.hash.sha256_len]u8,

    const algorithm = "sha256";
    pub const hex_len = 2 * stdx.crypto.hash.sha256_len;
    pub const text_len = algorithm.len + 1 + hex_len;

    /// Such as `sha256:e3b0c4...`.
    pub fn text(digest: Digest) [text_len]u8 {
        return (algorithm ++ ":").* ++ digest.hex();
    }

    /// Whether `text` gives this for some digest.
    pub fn is_text(value: []const u8) bool {
        return std.mem.startsWith(u8, value, algorithm ++ ":") and is_hex(value[algorithm.len + 1 ..]);
    }

    /// Whether `hex` gives this for some digest.
    pub fn is_hex(value: []const u8) bool {
        if (value.len != hex_len) return false;
        for (value) |digit| switch (digit) {
            '0'...'9', 'a'...'f' => {},
            else => return false,
        };
        return true;
    }

    /// The name of the blob in the folder `blobs/sha256` of a layout.
    pub fn hex(digest: Digest) [hex_len]u8 {
        return std.fmt.bytesToHex(digest.bytes, .lower);
    }
};

/// What names a blob.
pub const Descriptor = struct {
    digest: Digest,
    /// In bytes.
    size: u64,

    pub fn of(crypto: Context, blob: []const u8) Descriptor {
        var descriptor: Descriptor = .{ .digest = undefined, .size = blob.len };
        // A hash fails only for a CPU that chapulin does not know, and stdx detects the CPU.
        crypto.hash.sha256(&descriptor.digest.bytes, blob) catch unreachable;
        return descriptor;
    }
};

/// Hashes and counts the bytes of a blob on their way to another writer. Write to `hashed.writer`.
pub const BlobWriter = struct {
    hashed: std.Io.Writer.Hashed(Counter),

    const Counter = struct {
        sha256: Sha256,
        size: u64 = 0,

        pub fn update(counter: *Counter, bytes: []const u8) void {
            counter.sha256.update(bytes);
            counter.size += bytes.len;
        }
    };

    pub fn init(crypto: Context, out: *std.Io.Writer, buffer: []u8) BlobWriter {
        // As in `Descriptor.of`.
        const sha256 = Sha256.init(crypto) catch unreachable;
        return .{ .hashed = .initHasher(out, .{ .sha256 = sha256 }, buffer) };
    }

    /// Call it once, after the last byte.
    pub fn finish(blob: *BlobWriter) std.Io.Writer.Error!Descriptor {
        try blob.hashed.writer.flush();
        var descriptor: Descriptor = .{ .digest = undefined, .size = blob.hashed.hasher.size };
        blob.hashed.hasher.sha256.final(&descriptor.digest.bytes);
        return descriptor;
    }
};

pub const Image = struct {
    architecture: Architecture,
    /// The program that a container runs, and its first arguments.
    entrypoint: []const []const u8,
    /// A tar file that is not compressed.
    layer: Descriptor,
};

/// The blobs of an image besides its layer. The texts are in the memory that `write` got.
pub const Documents = struct {
    configuration: []const u8,
    manifest: []const u8,
    /// The file `index.json` of a layout.
    index: []const u8,
    /// The file `manifest.json`, which is not a part of OCI. `docker load` needs it when Docker does not keep its images in
    /// containerd.
    docker_manifest: []const u8,
    /// The digest of the image.
    digest: Digest,

    pub fn write(crypto: Context, image: Image, memory: []u8) error{NoSpaceLeft}!Documents {
        const layer_digest = image.layer.digest.text();
        const configuration = try encode(crypto, memory, Configuration{
            .architecture = image.architecture,
            .config = .{ .Entrypoint = image.entrypoint },
            .rootfs = .{ .diff_ids = &.{&layer_digest} },
        });
        const configuration_descriptor: Descriptor = .of(crypto, configuration);
        const configuration_digest = configuration_descriptor.digest.text();
        const after_configuration = memory[configuration.len..];
        const manifest = try encode(crypto, after_configuration, Manifest{
            .config = .{ .mediaType = configuration_type, .digest = &configuration_digest, .size = configuration_descriptor.size },
            .layers = &.{.{ .mediaType = layer_type, .digest = &layer_digest, .size = image.layer.size }},
        });
        const manifest_descriptor: Descriptor = .of(crypto, manifest);
        const manifest_digest = manifest_descriptor.digest.text();
        const index = try encode(crypto, after_configuration[manifest.len..], Index{
            .manifests = &.{.{ .mediaType = manifest_type, .digest = &manifest_digest, .size = manifest_descriptor.size }},
        });
        const docker_manifest = try encode(crypto, after_configuration[manifest.len + index.len ..], [_]DockerManifest{.{
            .Config = &(blobs_prefix.* ++ configuration_descriptor.digest.hex()),
            .Layers = &.{&(blobs_prefix.* ++ image.layer.digest.hex())},
        }});
        return .{ .configuration = configuration, .manifest = manifest, .index = index, .docker_manifest = docker_manifest, .digest = manifest_descriptor.digest };
    }
};

/// The folder of a layout that holds the blobs, as the name of each folder on the way to it. Each blob has the name
/// `Digest.hex`.
pub const blobs_folders = [_][]const u8{ "blobs", "sha256" };
const blobs_prefix = "blobs/sha256/";

/// The file `oci-layout`, which says that a folder is an image layout.
pub const layout_file = "{\"imageLayoutVersion\":\"1.0.0\"}";

const configuration_type = "application/vnd.oci.image.config.v1+json";
const manifest_type = "application/vnd.oci.image.manifest.v1+json";
const index_type = "application/vnd.oci.image.index.v1+json";
const layer_type = "application/vnd.oci.image.layer.v1.tar";

// The JSON documents. Their fields have the names of the specification.

const Configuration = struct {
    architecture: Architecture,
    os: []const u8 = "linux",
    config: struct { Entrypoint: []const []const u8 },
    rootfs: struct { type: []const u8 = "layers", diff_ids: []const []const u8 },
};

const JsonDescriptor = struct { mediaType: []const u8, digest: []const u8, size: u64 };

const Manifest = struct {
    schemaVersion: u8 = 2,
    mediaType: []const u8 = manifest_type,
    config: JsonDescriptor,
    layers: []const JsonDescriptor,
};

const Index = struct {
    schemaVersion: u8 = 2,
    mediaType: []const u8 = index_type,
    manifests: []const JsonDescriptor,
};

/// The paths start at the folder of the layout.
const DockerManifest = struct { Config: []const u8, Layers: []const []const u8 };

/// The texts of an image must be UTF-8.
fn encode(crypto: Context, memory: []u8, document: anytype) error{NoSpaceLeft}![]const u8 {
    return json.encode_value(@TypeOf(document), &document, memory, .{ .framing = .text, .escapes = .required, .whitespace = .minified, .null_members = .omitted }, crypto.features) catch |err| switch (err) {
        error.NoSpaceLeft => error.NoSpaceLeft,
        else => unreachable,
    };
}

/// Whether `Documents.write` wrote this `index.json`. Its index names one image, with no tag. An index of another tool has
/// another form.
pub fn is_own_index(index: []const u8) bool {
    const start = "{\"schemaVersion\":2,\"mediaType\":\"" ++ index_type ++ "\",\"manifests\":[{\"mediaType\":\"" ++ manifest_type ++ "\",\"digest\":\"sha256:";
    const digest = std.mem.cutPrefix(u8, index, start) orelse return false;
    if (digest.len < Digest.hex_len) return false;
    const size = std.mem.cutPrefix(u8, digest[Digest.hex_len..], "\",\"size\":") orelse return false;
    return std.mem.eql(u8, std.mem.trimStart(u8, size, "0123456789"), "}]}");
}

/// Whether a registry takes the text as a part of the name of a repository. The rule is `<name>` of the distribution
/// specification, without the slashes.
pub fn is_repository_name(name: []const u8) bool {
    if (name.len == 0 or !is_lower_or_digit(name[0]) or !is_lower_or_digit(name[name.len - 1])) return false;
    var start: usize = 0;
    while (start < name.len) {
        const length = separator_length(name[start..]) orelse return false;
        start += length + 1;
    }
    return true;
}

/// The bytes before the next letter or digit, or null when they are no separator: one dot, one or two underscores, or
/// any number of hyphens.
fn separator_length(text: []const u8) ?usize {
    const length = for (text, 0..) |byte, index| {
        if (is_lower_or_digit(byte)) break index;
    } else return null;
    const separator = text[0..length];
    const is_valid = std.mem.eql(u8, separator, ".") or std.mem.eql(u8, separator, "_") or std.mem.eql(u8, separator, "__") or
        std.mem.allEqual(u8, separator, '-');
    return if (is_valid) length else null;
}

fn is_lower_or_digit(byte: u8) bool {
    return std.ascii.isLower(byte) or std.ascii.isDigit(byte);
}

/// Whether a name in the path starts with `.wh.`. Such a name removes a file of an earlier layer, and is never a file itself.
pub fn is_whiteout(path: []const u8) bool {
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |name| {
        if (std.mem.startsWith(u8, name, ".wh.")) return true;
    }
    return false;
}

test {
    _ = executable;
    // `-Dtest-filter` can leave out every test that uses this function, and stdx needs it to link.
    _ = &stdx.crypto.init;
}

const testing = std.testing;

/// For tests, of which none draws a random byte.
pub fn test_crypto() Context {
    return stdx.crypto.init(.detect(), .{ .ptr = undefined, .fillFn = fill_with_zeros });
}

fn fill_with_zeros(_: *anyopaque, bytes: []u8) void {
    @memset(bytes, 0);
}

test "the text of a digest" {
    const digest: Digest = .{ .bytes = @splat(0xa1) };
    try std.testing.expect(Digest.is_text(&digest.text()));
    for ([_][]const u8{ "", "sha256:", "sha256:0", "a1" ** 32, "sha512:" ++ "a1" ** 32, "sha256:" ++ "A1" ** 32, "sha256:" ++ "a1" ** 33 }) |text| try std.testing.expect(!Digest.is_text(text));
}

test "the names of repositories" {
    for ([_][]const u8{ "a", "platform-api", "a.b_c__d--e", "9" }) |name| try testing.expect(is_repository_name(name));
    for ([_][]const u8{ "", "-a", "a-", "A", "a..b", "a___b", "a.-b", "a/b", "é" }) |name| try testing.expect(!is_repository_name(name));
}

test "an index of another tool" {
    const crypto = test_crypto();
    var memory: [2048]u8 = undefined;
    const documents = try Documents.write(crypto, .{ .architecture = .arm64, .entrypoint = &.{"/a"}, .layer = .of(crypto, "") }, &memory);
    try testing.expect(is_own_index(documents.index));
    const start = documents.index[0 .. documents.index.len - "}]}".len];
    for ([_][]const u8{ "", "{}", start, documents.index[0..150] }) |index| try testing.expect(!is_own_index(index));
    var other: [1024]u8 = undefined;
    for ([_][]const u8{ ",\"annotations\":{\"org.opencontainers.image.ref.name\":\"1\"}}]}", "},{\"digest\":\"sha256:0\",\"size\":1}]}" }) |end|
        try testing.expect(!is_own_index(try std.fmt.bufPrint(&other, "{s}{s}", .{ start, end })));
}

test "the documents of an image" {
    const crypto = test_crypto();
    var memory: [2048]u8 = undefined;
    const layer: Descriptor = .of(crypto, "");
    const documents = try Documents.write(crypto, .{ .architecture = .arm64, .entrypoint = &.{ "/bin/a", "b" }, .layer = layer }, &memory);
    const empty = "sha256:e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
    try testing.expectEqualStrings(
        \\{"architecture":"arm64","os":"linux","config":{"Entrypoint":["/bin/a","b"]},"rootfs":{"type":"layers","diff_ids":["
    ++ empty ++
        \\"]}}
    , documents.configuration);
    const configuration: Descriptor = .of(crypto, documents.configuration);
    var expected: [1024]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(
        &expected,
        \\{{"schemaVersion":2,"mediaType":"application/vnd.oci.image.manifest.v1+json","config":{{"mediaType":"application/vnd.oci.image.config.v1+json","digest":"{s}","size":{d}}},"layers":[{{"mediaType":"application/vnd.oci.image.layer.v1.tar","digest":"{s}","size":0}}]}}
    ,
        .{ configuration.digest.text(), configuration.size, empty },
    ), documents.manifest);
    try testing.expectEqualStrings(try std.fmt.bufPrint(
        &expected,
        \\{{"schemaVersion":2,"mediaType":"application/vnd.oci.image.index.v1+json","manifests":[{{"mediaType":"application/vnd.oci.image.manifest.v1+json","digest":"{s}","size":{d}}}]}}
    ,
        .{ documents.digest.text(), documents.manifest.len },
    ), documents.index);
    try testing.expectEqualStrings(try std.fmt.bufPrint(
        &expected,
        \\[{{"Config":"blobs/sha256/{s}","Layers":["blobs/sha256/{s}"]}}]
    ,
        .{ configuration.digest.hex(), layer.digest.hex() },
    ), documents.docker_manifest);
    for (0..documents.configuration.len + documents.manifest.len + documents.index.len + documents.docker_manifest.len) |space| {
        try testing.expectError(error.NoSpaceLeft, Documents.write(crypto, .{ .architecture = .arm64, .entrypoint = &.{ "/bin/a", "b" }, .layer = layer }, memory[0..space]));
    }
}

test "a blob has the same descriptor in pieces" {
    const crypto = test_crypto();
    var out_buffer: [64]u8 = undefined;
    var out: std.Io.Writer = .fixed(&out_buffer);
    var buffer: [7]u8 = undefined;
    var blob: BlobWriter = .init(crypto, &out, &buffer);
    for ([_][]const u8{ "a", "longer than the buffer", "", "b" }) |part| try blob.hashed.writer.writeAll(part);
    try testing.expectEqual(Descriptor.of(crypto, "alonger than the bufferb"), try blob.finish());
    try testing.expectEqualStrings("alonger than the bufferb", out.buffered());
}
