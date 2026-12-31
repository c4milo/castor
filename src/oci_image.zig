//! `oci_image`: an OCI image whose files are finished. The call gives the file the digest of the image, so that a
//! resource can name exactly that image.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("limits.zig");
const oci = @import("oci");
const Element = @import("resources/scope.zig").Scope.Element;
const Mistake = @import("mistake.zig").Mistake;
const split_help = @import("message_parts.zig").split_help;
const path_module = @import("path.zig");
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Rule = dique.Rule;

pub const function = "oci_image";

/// From the path of each file in the image to its path on this computer.
pub const ImageFiles = alondra.Dict([]const u8, []const u8);

/// The arguments of `oci_image`.
pub const Declaration = struct {
    name: []const u8,
    files: ImageFiles,
    architecture: oci.Architecture,
    entrypoint: []const []const u8,

    pub const rules = .{
        .name = Rule.custom,
        .files = Rule.custom,
        .entrypoint = Rule{ .text = .{ .characters_max = limits.image_path_characters_max } },
    };

    fn check(image: Declaration, scope: Scope) Error!void {
        if (image.name.len > limits.image_name_bytes_max or !oci.is_repository_name(image.name))
            return scope.refuse("name", "\"{s}\" is not the name of an image, such as web-server: {d} characters at most, lowercase letters and digits, with \".\", \"_\", \"__\" or hyphens between them", .{ image.name, limits.image_name_bytes_max });
        try check_files(scope, image.files);
        if (image.entrypoint.len == 0) return scope.refuse("entrypoint", "the image needs a program to run", .{});
        if (!path_module.is_absolute(image.entrypoint[0])) return scope.refuse("entrypoint", "\"{s}\" is not a path in the image, such as /usr/bin/server", .{image.entrypoint[0]});
    }
};

/// What a call of `oci_image` returns.
pub const OciImage = struct {
    name: []const u8,
    /// Such as `sha256:e3b0c4...`.
    digest: []const u8,
};

/// Reads the files of an image, by their paths on this computer. The library does no I/O, so its host does.
pub const FileReader = struct {
    context: ?*anyopaque,
    read_program: *const fn (context: ?*anyopaque, path: []const u8) Program,
    hash_layer: *const fn (context: ?*anyopaque, files: ImageFiles) Layer,
    crypto: stdx.crypto.Context,

    pub const Program = union(enum) {
        file: struct {
            /// The path for a message.
            path: []const u8,
            /// The first `oci.executable.header_bytes` of the file, or all of a shorter one.
            header: []const u8,
        },
        /// Also for a file that is not executable.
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

    pub fn init(gpa: Allocator, reader: ?FileReader) Allocator.Error!ImageList {
        return .{ .entries = try .initCapacity(gpa, limits.images_max), .reader = reader };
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
        const scope: Scope = .{ .evaluator = evaluator, .mistake = &images.mistake };
        try dique.check(scope, declaration);
        try declaration.check(scope);
        try images.refuse_duplicate(scope, declaration.name);
        if (images.entries.items.len == limits.images_max) return scope.fail("the files declare more than {d} images", .{limits.images_max});
        const reader = images.reader orelse return scope.fail("this program cannot read the files of an image", .{});
        try check_program(scope, reader, declaration);
        const layer = switch (reader.hash_layer(reader.context, declaration.files)) {
            .descriptor => |descriptor| descriptor,
            .refused => |refusal| return refuse_file(scope, declaration.files, refusal),
        };
        var image: Image = .{ .declaration = declaration, .layer = layer, .digest = undefined, .trace = try evaluator.capture_trace() };
        var memory: [limits.image_documents_bytes]u8 = undefined;
        const documents = image.write_documents(reader.crypto, &memory) catch return scope.refuse("entrypoint", "the arguments are too long", .{});
        image.digest = documents.digest;
        images.entries.appendAssumeCapacity(image);
        return .{ .name = declaration.name, .digest = (try evaluator.intern(&image.digest.text())).text() };
    }

    fn refuse_duplicate(images: *const ImageList, scope: Scope, name: []const u8) Error!void {
        for (images.entries.items) |image| {
            if (!std.mem.eql(u8, image.declaration.name, name)) continue;
            const position = image.trace.call(0).position;
            scope.mistake.headline.print("The oci_image at {s}:{d}:{d} has the same name", .{ position.file, position.line, position.column });
            return scope.fail("{s}:{d}:{d} already declares one with the same name", .{ position.file, position.line, position.column });
        }
    }
};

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
    const source = source_of(declaration.files, program) orelse return scope.refuse("entrypoint", "the image has no file \"{s}\"", .{program});
    const file = switch (reader.read_program(reader.context, source)) {
        .file => |file| file,
        .refused => |refusal| return refuse_file(scope, declaration.files, refusal),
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
        const folder = std.mem.cutSuffix(u8, refused, file.value) orelse continue;
        if (folder.len > 0 and !std.mem.endsWith(u8, folder, "/")) continue;
        if (found != null) return null;
        found = file.value;
    }
    return found;
}

fn refuse_file(scope: Scope, files: ImageFiles, refusal: FileReader.Refusal) Error {
    scope.mistake.value = find_source(files, refusal.path);
    const problem, const next = split_help(refusal.reason);
    if (std.mem.startsWith(u8, problem, "write ")) {
        // This reason says only how to repair the mistake.
        scope.mistake.headline.print("castor cannot use the path {s}", .{refusal.path});
        scope.mistake.help.print("W{s}", .{problem[1..]});
    } else {
        scope.mistake.headline.print("{s}: {s}", .{ refusal.path, problem });
        if (next) |help| scope.mistake.help.print("{s}", .{help});
    }
    return scope.refuse("files", "{s}: {s}", .{ refusal.path, refusal.reason });
}

/// The path on this computer of a file of the image.
fn source_of(files: ImageFiles, path: []const u8) ?[]const u8 {
    for (files.entries) |file| {
        if (std.mem.eql(u8, file.key, path)) return file.value;
    }
    return null;
}

/// Where a check fails, for dique.
const Scope = struct {
    evaluator: *alondra.Evaluator,
    mistake: *Mistake,
    element: ?Element = null,

    pub const Error = alondra.Error;
    pub const list_elements_max = limits.list_elements_max;

    pub fn at(scope: Scope, element: Element) Scope {
        return .{ .evaluator = scope.evaluator, .mistake = scope.mistake, .element = element };
    }

    fn fail(scope: Scope, comptime format: []const u8, arguments: anytype) Scope.Error {
        scope.mistake.keep_reason(function, 0, format, arguments);
        return scope.evaluator.fail(function ++ ": " ++ format, arguments);
    }

    /// A null name means the element itself.
    pub fn refuse(scope: Scope, name: ?[]const u8, comptime format: []const u8, arguments: anytype) Scope.Error {
        const element: Element = scope.element orelse .{ .list = name.? };
        element.add_steps(scope.mistake);
        scope.mistake.keep_reason(function, std.fmt.count("{f}", .{element}), format, arguments);
        return scope.evaluator.fail(function ++ ": for parameter {f}: " ++ format, .{element} ++ arguments);
    }
};
