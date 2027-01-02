//! `oci_image`: an OCI image whose files are finished. The call gives the file the digest of the image, so that a
//! resource can name exactly that image.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const disk_image = @import("disk_image.zig");
const iso_image = @import("iso_image.zig");
const limits = @import("limits.zig");
const oci = @import("oci");
const Mistake = @import("mistake.zig").Mistake;
const path_module = @import("path.zig");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Rule = dique.Rule;
const Scope = @import("image_scope.zig").Scope;

pub const function = "oci_image";

/// From the path of each file in the image to its path on this computer.
pub const ImageFiles = alondra.Dict([]const u8, []const u8);

/// All files of an image.
pub const ImageContent = struct {
    /// The path on this computer of a tar file with a root file system.
    rootfs: ?[]const u8 = null,
    /// A file of this list takes the place of one in `rootfs`.
    files: ImageFiles,
};

/// The arguments of `oci_image`.
pub const Declaration = struct {
    name: []const u8,
    /// The path on this computer of a tar file.
    rootfs: ?[]const u8 = null,
    files: ImageFiles = .{ .entries = &.{} },
    architecture: oci.Architecture,
    entrypoint: []const []const u8,

    pub const rules = .{
        .name = Rule.custom,
        .rootfs = Rule{ .text = .{ .characters_max = limits.image_path_characters_max } },
        .files = Rule.custom,
        .entrypoint = Rule{ .text = .{ .characters_max = limits.image_path_characters_max } },
    };

    pub fn content(image: Declaration) ImageContent {
        return .{ .rootfs = image.rootfs, .files = image.files };
    }

    fn check(image: Declaration, scope: Scope) Error!void {
        if (!is_image_name(image.name)) return scope.refuse("name", name_rule, .{ image.name, limits.image_name_bytes_max });
        try check_files(scope, image.files);
        if (image.entrypoint.len == 0) return scope.refuse("entrypoint", "the image needs a program to run", .{});
        if (!path_module.is_absolute(image.entrypoint[0])) return scope.refuse("entrypoint", "\"{s}\" is not a path in the image, such as /usr/bin/server", .{image.entrypoint[0]});
    }
};

/// The message for a name that `is_image_name` refuses.
pub const name_rule = "\"{s}\" is not the name of an image, such as web-server: {d} characters at most, lowercase letters and digits, with \".\", \"_\", \"__\" or hyphens between them";

pub fn is_image_name(name: []const u8) bool {
    return name.len <= limits.image_name_bytes_max and oci.is_repository_name(name);
}

/// What a call of `oci_image` returns.
pub const OciImage = struct {
    name: []const u8,
    /// Such as `sha256:e3b0c4...`.
    digest: []const u8,

    /// `oci_image` checked both.
    pub const rules = .{ .name = Rule.any, .digest = Rule.any };
};

/// Reads the files of an image, by their paths on this computer. The library does no I/O, so its host does.
pub const FileReader = struct {
    context: ?*anyopaque,
    /// Reads the start of the program at a path of the image. The path can have symbolic links of `rootfs`.
    read_program: *const fn (context: ?*anyopaque, content: ImageContent, path: []const u8) Program,
    hash_layer: *const fn (context: ?*anyopaque, content: ImageContent) ImageLayer,
    /// Reads the first `bytes_max` bytes of a file, or all of a shorter one.
    read_start: *const fn (context: ?*anyopaque, path: []const u8, bytes_max: usize) Start,
    /// Hashes a whole file.
    hash_file: *const fn (context: ?*anyopaque, path: []const u8) Layer,
    /// Hashes a disk image without its signature: first the bytes of the certificate, if it has one, and then the disk up to
    /// the end of its partition. The digest of its recipe takes the place of a kernel that castor compiles.
    hash_disk: *const fn (context: ?*anyopaque, disk: *const disk_image.Disk) Layer,
    /// Hashes an ISO image without its signatures. The digest of its recipe takes the place of a kernel that castor compiles.
    hash_iso: *const fn (context: ?*anyopaque, iso: *const iso_image.Iso) Layer,
    crypto: stdx.crypto.Context,

    pub const Program = union(enum) {
        file: struct {
            /// The path for a message.
            path: []const u8,
            /// The first `oci.executable.header_bytes` of the file, or all of a shorter one.
            header: []const u8,
        },
        /// The image has no file at the path.
        missing,
        /// Also for a file that is not executable.
        refused: Refusal,
    };

    pub const ImageLayer = union(enum) {
        layer: struct {
            descriptor: oci.Descriptor,
            /// The first name in `rootfs` that a system for boot needs for itself, such as `init`.
            reserved_name: ?[]const u8 = null,
        },
        refused: Refusal,
    };

    pub const Start = union(enum) {
        file: struct {
            /// The path for a message.
            path: []const u8,
            /// The caller can change them.
            bytes: []u8,
            /// Of the whole file.
            size: u64,
        },
        refused: Refusal,
    };

    pub const Layer = union(enum) {
        descriptor: oci.Descriptor,
        refused: Refusal,
    };

    /// A file that the host cannot read. The texts stay valid as long as the host's memory does.
    pub const Refusal = struct {
        path: []const u8,
        reason: []const u8,
    };
};

pub const Image = struct {
    declaration: Declaration,
    layer: oci.Descriptor,
    /// As in `FileReader.ImageLayer`.
    reserved_name: ?[]const u8,
    digest: oci.Digest,
    /// The calls that declared it. The innermost is the first.
    trace: alondra.StackTrace,

    /// The documents of the image. The texts are in `memory`, of `limits.image_documents_bytes`.
    pub fn write_documents(image: *const Image, crypto: stdx.crypto.Context, memory: []u8) error{NoSpaceLeft}!oci.Documents {
        return .write(crypto, .{ .architecture = image.declaration.architecture, .entrypoint = image.declaration.entrypoint, .layer = image.layer }, memory);
    }
};

/// The images that the files declared, in the order of the calls. Their texts belong to the evaluator.
pub const ImageList = struct {
    entries: std.ArrayList(Image),
    reader: ?FileReader,
    /// What the check that failed knows about the mistake.
    mistake: Mistake = .{},
    isos: *const iso_image.IsoList,
    disks: *const disk_image.DiskList,

    pub fn init(gpa: Allocator, reader: ?FileReader, isos: *const iso_image.IsoList, disks: *const disk_image.DiskList) Allocator.Error!ImageList {
        return .{ .entries = try .initCapacity(gpa, limits.images_max), .reader = reader, .isos = isos, .disks = disks };
    }

    pub fn deinit(images: *ImageList, gpa: Allocator) void {
        images.entries.deinit(gpa);
        images.* = undefined;
    }

    /// Forgets the images, and keeps the memory.
    pub fn clear(images: *ImageList) void {
        images.entries.clearRetainingCapacity();
        images.mistake = .{};
    }

    /// Gives the files the function and its types. `images` must not move.
    pub fn define(images: *ImageList, evaluator: *alondra.Evaluator) Error!void {
        try evaluator.define_type(oci.Architecture);
        try evaluator.define_type(OciImage);
        try evaluator.define_function(function, images, declare);
    }

    fn declare(images: *ImageList, evaluator: *alondra.Evaluator, declaration: Declaration) Error!OciImage {
        const scope: Scope = .{ .evaluator = evaluator, .function = function, .mistake = &images.mistake };
        try dique.check(scope, declaration);
        try declaration.check(scope);
        try images.refuse_duplicate(scope, declaration.name);
        if (images.entries.items.len == limits.images_max) return scope.fail("the files declare more than {d} images", .{limits.images_max});
        const reader = images.reader orelse return scope.fail("this program cannot read the files of an image", .{});
        try check_program(scope, reader, declaration);
        const layer = switch (reader.hash_layer(reader.context, declaration.content())) {
            .layer => |layer| layer,
            .refused => |refusal| return refuse_file(scope, declaration, refusal),
        };
        var image: Image = .{ .declaration = declaration, .layer = layer.descriptor, .reserved_name = layer.reserved_name, .digest = undefined, .trace = try evaluator.capture_trace() };
        var memory: [limits.image_documents_bytes]u8 = undefined;
        const documents = image.write_documents(reader.crypto, &memory) catch return scope.refuse("entrypoint", "the arguments are too long", .{});
        image.digest = documents.digest;
        images.entries.appendAssumeCapacity(image);
        return .{ .name = declaration.name, .digest = (try evaluator.intern(&image.digest.text())).text() };
    }

    /// The image that a call returned. The pointer stays valid until `clear`.
    pub fn find(images: *const ImageList, result: OciImage) ?*const Image {
        for (images.entries.items) |*image| {
            if (std.mem.eql(u8, image.declaration.name, result.name) and std.mem.eql(u8, &image.digest.text(), result.digest)) return image;
        }
        return null;
    }

    fn refuse_duplicate(images: *const ImageList, scope: Scope, name: []const u8) Error!void {
        for (images.entries.items) |*image| {
            if (std.mem.eql(u8, image.declaration.name, name)) return scope.refuse_duplicate(&image.trace);
        }
        for (images.isos.entries.items) |*iso| {
            if (is_file_of(name, iso.declaration.name, iso_image.Iso.file_extension)) return scope.refuse_same_file(iso.declaration.name, iso_image.Iso.file_extension, &iso.trace);
        }
        for (images.disks.entries.items) |*disk| {
            if (is_file_of(name, disk.declaration.name, disk_image.Disk.file_extension)) return scope.refuse_same_file(disk.declaration.name, disk_image.Disk.file_extension, &disk.trace);
        }
    }
};

/// Whether `name` is the file that `castor build` writes for the ISO image or the disk image `other`.
pub fn is_file_of(name: []const u8, other: []const u8, extension: []const u8) bool {
    return std.mem.eql(u8, std.mem.cutSuffix(u8, name, extension) orelse return false, other);
}

fn check_files(scope: Scope, files: ImageFiles) Error!void {
    for (files.entries) |file| {
        try dique.check_text(scope, "files", file.key, limits.image_path_characters_max);
        try dique.check_text(scope, "files", file.value, limits.image_path_characters_max);
        if (!path_module.is_absolute(file.key)) return scope.refuse("files", "\"{s}\" is not a path in the image, such as /usr/bin/server", .{file.key});
        if (oci.is_whiteout(file.key)) return scope.refuse("files", "{s} has a name that removes a file from an image", .{file.key});
        if (has_long_name(file.key)) return scope.refuse("files", "a part of {s} has more than {d} bytes", .{ file.key, limits.image_file_name_bytes_max });
        for (files.entries) |other| {
            if (is_in_folder(other.key, file.key)) return scope.refuse("files", "{s} cannot be a file and the folder of {s}", .{ file.key, other.key });
        }
    }
}

fn has_long_name(path: []const u8) bool {
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |name| {
        if (name.len > limits.image_file_name_bytes_max) return true;
    }
    return false;
}

/// Whether `path` is below `folder`.
fn is_in_folder(path: []const u8, folder: []const u8) bool {
    return path.len > folder.len and path[folder.len] == '/' and std.mem.startsWith(u8, path, folder);
}

/// Refuses a program that cannot run in the image. This reads the start of one file, so it comes before the hash of all of them.
fn check_program(scope: Scope, reader: FileReader, declaration: Declaration) Error!void {
    const program = declaration.entrypoint[0];
    scope.mistake.value = program;
    const file = switch (reader.read_program(reader.context, declaration.content(), program)) {
        .file => |file| file,
        .missing => return scope.refuse("entrypoint", "the image has no file \"{s}\"", .{program}),
        .refused => |refusal| return refuse_file(scope, declaration, refusal),
    };
    const problem = oci.executable.check(file.header, declaration.architecture) orelse return;
    switch (problem) {
        .not_a_program => return scope.refuse("entrypoint", "{s} is not a program for Linux", .{file.path}),
        .script => return scope.refuse("entrypoint", "{s} is a script. Name its interpreter first, such as [\"/bin/sh\", \"{s}\"]", .{ file.path, program }),
        .other_architecture => return scope.refuse("entrypoint", "{s} is not a program for {t}, the architecture of the image", .{ file.path, declaration.architecture }),
    }
}

/// The path that the file gives to a refused file, or null when it could be more than one. The path of a refusal can start with
/// the folder of the file.
fn find_source(files: ImageFiles, refused: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (files.entries) |file| {
        if (!is_shown_path(refused, file.value)) continue;
        if (found != null) return null;
        found = file.value;
    }
    return found;
}

fn refuse_file(scope: Scope, declaration: Declaration, refusal: FileReader.Refusal) Error {
    const source = find_source(declaration.files, refusal.path);
    if (declaration.rootfs) |rootfs| {
        // For `root.tar` and `old/root.tar`, the longer path is the right one.
        const is_file = if (source) |file| file.len > rootfs.len else false;
        if (!is_file and is_shown_path(refusal.path, rootfs)) {
            scope.mistake.value = rootfs;
            return scope.refuse_file("rootfs", refusal.path, refusal.reason);
        }
    }
    scope.mistake.value = source;
    return scope.refuse_file("files", refusal.path, refusal.reason);
}

/// Whether a message shows `path` as `shown`, which can start with the folder of the file.
fn is_shown_path(shown: []const u8, path: []const u8) bool {
    const folder = std.mem.cutSuffix(u8, shown, path) orelse return false;
    return folder.len == 0 or std.mem.endsWith(u8, folder, "/");
}
