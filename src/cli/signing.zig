//! Reads the key of `--secure-boot-key`, and gives each image with a certificate its signature.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");

const DiskBuild = io_module.disk_file.DiskBuild;
const Io = std.Io;
const IsoBuild = io_module.iso_file.IsoBuild;
const LayerFiles = io_module.LayerFiles;
const PrivateKey = io_module.PrivateKey;
const Signature = io_module.system_files.Signature;
const source_files = io_module.source_files;

pub const key_option = "--secure-boot-key";

/// A file that castor signs.
const Signed = struct {
    name: []const u8,
    extension: []const u8,
    certificate: []const u8,
    /// The certificate as castor checked it.
    checked: castor.CheckedCertificate,

    fn of(image: anytype) ?Signed {
        const path: ?[]const u8 = image.declaration.certificate;
        const checked: ?castor.CheckedCertificate = image.certificate;
        return .{ .name = image.declaration.name, .extension = @TypeOf(image.*).file_extension, .certificate = path orelse return null, .checked = checked.? };
    }

    fn first(isos: []const IsoBuild, disks: []const DiskBuild) ?Signed {
        for (isos) |iso| return .of(iso.image);
        for (disks) |disk| return Signed.of(disk.image) orelse continue;
        return null;
    }
};

/// Whether castor must sign one of the images.
pub fn needs_key(isos: []const IsoBuild, disks: []const DiskBuild) bool {
    return Signed.first(isos, disks) != null;
}

pub const Signing = struct {
    layers: *LayerFiles,
    /// The path of the private key, or null when the person gave none.
    key_path: ?[]const u8,
    /// Gets what is wrong.
    reason: *Io.Writer,

    /// Sets `signature` of each image with a certificate. The certificates have the same key, so each image uses `key`, which the caller
    /// wipes. It fails with `error.Refused` after it has written what is wrong to `reason`.
    pub fn sign(signing: Signing, isos: []IsoBuild, disks: []DiskBuild, key: *PrivateKey) !void {
        const layers = signing.layers;
        const signed = Signed.first(isos, disks) orelse return;
        const key_path = signing.key_path orelse return signing.refuse("{f}{s} needs the private key of the certificate {f}. Give its path with {s} <key file>", .{ visible(signed.name), signed.extension, visible(layers.sources.shown_path(signed.certificate)), key_option });
        const key_memory = try layers.sources.arena.alloc(u8, castor.limits.source_bytes_max);
        defer std.crypto.secureZero(u8, key_memory);
        const key_text = Io.Dir.cwd().readFile(layers.sources.io, key_path, key_memory) catch |err| return signing.refuse_key(source_files.reason(err));
        for (isos) |*one| one.signature = try signing.sign_one(Signed.of(one.image).?, key_text, key);
        for (disks) |*one| one.signature = try signing.sign_one(Signed.of(one.image) orelse continue, key_text, key);
    }

    /// Checks that the key belongs to the certificate of the image.
    fn sign_one(signing: Signing, signed: Signed, key_text: []const u8, key: *PrivateKey) !Signature {
        return Signature.init(signing.layers, signed.certificate, signed.checked.digest, key_text, key) catch |err| signing.refuse_signature(signed, err);
    }

    fn refuse_signature(signing: Signing, signed: Signed, err: anyerror) anyerror {
        const certificate = visible(signing.layers.sources.shown_path(signed.certificate));
        return switch (err) {
            error.InvalidKey => signing.refuse_key("it has no complete PRIVATE KEY block in PEM form. To convert an RSA key, run openssl pkey -in <key file> -out <new file>"),
            error.EncryptedKey => signing.refuse_key("a password protects it, and castor cannot ask for one"),
            error.OtherKey => signing.refuse("cannot sign {f}{s} with {f}: it is not the RSA private key of the certificate {f}", .{ visible(signed.name), signed.extension, visible(signing.key_path.?), certificate }),
            else => signing.refuse("cannot sign {f}{s}: the certificate {f} changed while castor ran", .{ visible(signed.name), signed.extension, certificate }),
        };
    }

    fn refuse_key(signing: Signing, reason: []const u8) anyerror {
        return signing.refuse("cannot sign with {f}: {s}", .{ visible(signing.key_path.?), reason });
    }

    fn refuse(signing: Signing, comptime format: []const u8, arguments: anytype) anyerror {
        try signing.reason.print(format, arguments);
        return error.Refused;
    }
};

fn visible(text: []const u8) castor.VisibleText {
    return .{ .text = text };
}
