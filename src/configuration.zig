//! Runs the files of a configuration, and keeps what they declare.
const std = @import("std");
const alondra = @import("alondra");
const aws = @import("resources/aws.zig");
const cidr_functions = @import("builtin/cidr_functions.zig");
const coreweave = @import("resources/coreweave/coreweave.zig");
const limits = @import("limits.zig");
const oci_image = @import("oci_image.zig");

const Allocator = std.mem.Allocator;

pub const Configuration = struct {
    /// Owns the strings and the slices of `resources` and `images`. After an error, its `failure` tells what is wrong.
    evaluator: alondra.Evaluator,
    resources: aws.ResourceList,
    images: oci_image.ImageList,

    pub const Options = struct {
        /// Gives the files that `load` names.
        loader: ?alondra.Loader = null,
        /// Reads the files of the images. Without it, a file that declares an image fails.
        file_reader: ?oci_image.FileReader = null,
        /// Takes what the files print.
        printer: ?alondra.Printer = null,
    };

    pub fn init(configuration: *Configuration, gpa: Allocator, options: Options) Allocator.Error!void {
        configuration.resources = try .init(gpa);
        errdefer configuration.resources.deinit(gpa);
        configuration.images = try .init(gpa, options.file_reader);
        errdefer configuration.images.deinit(gpa);
        try configuration.evaluator.init(gpa, .{
            .heap_bytes = limits.heap_bytes,
            .steps_max = limits.steps_max,
            .dialect = .{ .types = .required },
            .loader = options.loader,
            .printer = options.printer,
        });
    }

    pub fn deinit(configuration: *Configuration, gpa: Allocator) void {
        configuration.evaluator.deinit(gpa);
        configuration.resources.deinit(gpa);
        configuration.images.deinit(gpa);
        configuration.* = undefined;
    }

    /// Runs the first file, and the files that it loads. The configuration must not move after this. Call it once.
    pub fn run(configuration: *Configuration, file_name: []const u8, source: []const u8) error{Failed}!void {
        std.debug.assert(configuration.resources.entries.items.len == 0);
        const evaluator = &configuration.evaluator;
        configuration.define() catch |err| return evaluator.explain(err);
        _ = evaluator.evaluate(file_name, source) catch return error.Failed;
    }

    fn define(configuration: *Configuration) alondra.Error!void {
        const evaluator = &configuration.evaluator;
        try evaluator.define("struct", alondra.struct_constructor());
        try evaluator.define("regex", try alondra.create_regex(evaluator));
        try evaluator.define_type(alondra.RegexMatch);
        try cidr_functions.define(evaluator);
        try aws.define(evaluator, &configuration.resources);
        try coreweave.define(evaluator, &configuration.resources);
        try configuration.images.define(evaluator);
    }
};
