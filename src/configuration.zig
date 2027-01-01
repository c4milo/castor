//! Runs the files of a configuration, and keeps what they declare. docs/library.md shows how a program uses it.
const std = @import("std");
const adoption = @import("resources/adoption.zig");
const alondra = @import("alondra");
const Answer = @import("resources/aws/data_source.zig").Answer;
const aws = @import("resources/aws/aws.zig");
const cidr_functions = @import("builtin/cidr_functions.zig");
const cloud_config = @import("builtin/cloud_init/cloud_config.zig");
const coreweave = @import("resources/coreweave/coreweave.zig");
const disk_image = @import("disk_image.zig");
const iso_image = @import("iso_image.zig");
const limits = @import("limits.zig");
const linux_kernel = @import("linux_kernel/linux_kernel.zig");
const Mistake = @import("mistake.zig").Mistake;
const oci_image = @import("oci_image.zig");
const project = @import("resources/project.zig");
const redfish = @import("resources/redfish/redfish.zig");
const SecretReader = @import("builtin/encrypted_secret.zig").SecretReader;

const Allocator = std.mem.Allocator;
const ResourceList = @import("resources/resource_list.zig").ResourceList;

pub const Configuration = struct {
    /// Owns the strings and the slices of `resources`, `images`, `isos` and `disks`. After an error, its `failure` tells what
    /// is wrong.
    evaluator: alondra.Evaluator,
    resources: ResourceList,
    images: oci_image.ImageList,
    /// What `cloud_config` knows about a wrong argument.
    cloud_config_mistake: Mistake,
    /// Whether the file of the last `run` defines a function `main`, which `run` does not call.
    defines_main: bool,
    isos: iso_image.IsoList,
    disks: disk_image.DiskList,
    /// What `linux_kernel` knows about a wrong argument.
    linux_kernel_mistake: Mistake,
    needs_project: bool,

    pub const Options = struct {
        /// Gives the files that `load` names.
        loader: ?alondra.Loader = null,
        /// Reads the files of the images. Without it, a file that declares an image fails.
        file_reader: ?oci_image.FileReader = null,
        /// Checks the files of secrets. Without it, a file that calls `encrypted_secret` fails.
        secret_reader: ?SecretReader = null,
        /// Takes what the files print.
        printer: ?alondra.Printer = null,
        /// The memory for the values and the compiled code of all the files of a run. More than 0.
        heap_bytes: usize = limits.heap_bytes,
        /// The steps of all the files of a run.
        steps_max: u64 = limits.steps_max,
        /// Whether files that declare resources must name their project. Without one, castor finds only the resources that the
        /// files adopt.
        needs_project: bool = true,
    };

    pub fn init(configuration: *Configuration, gpa: Allocator, options: Options) Allocator.Error!void {
        configuration.resources = try .init(gpa, &configuration.disks);
        errdefer configuration.resources.deinit(gpa);
        configuration.resources.secrets.reader = options.secret_reader;
        configuration.images = try .init(gpa, options.file_reader, &configuration.isos, &configuration.disks);
        errdefer configuration.images.deinit(gpa);
        configuration.isos = try .init(gpa, &configuration.images, &configuration.disks);
        errdefer configuration.isos.deinit(gpa);
        configuration.disks = try .init(gpa, &configuration.images, &configuration.isos);
        errdefer configuration.disks.deinit(gpa);
        try configuration.evaluator.init(gpa, .{
            .heap_bytes = options.heap_bytes,
            .steps_max = options.steps_max,
            .dialect = .{ .types = .required },
            .loader = options.loader,
            .printer = options.printer,
        });
        configuration.defines_main = false;
        configuration.cloud_config_mistake = .{};
        configuration.linux_kernel_mistake = .{};
        configuration.needs_project = options.needs_project;
    }

    pub fn deinit(configuration: *Configuration, gpa: Allocator) void {
        configuration.evaluator.deinit(gpa);
        configuration.resources.deinit(gpa);
        configuration.disks.deinit(gpa);
        configuration.isos.deinit(gpa);
        configuration.images.deinit(gpa);
        configuration.* = undefined;
    }

    /// Lets the files use a struct or an enum of the program by its name in Zig. The configuration must not move after this.
    pub fn define_type(configuration: *Configuration, comptime Type: type) error{Failed}!void {
        configuration.evaluator.define_type(Type) catch |err| return configuration.evaluator.explain(err);
    }

    /// Runs the first file, and the files that it loads. The configuration must not move after this. `source`, and each source
    /// that the loader gives, must stay valid until `reset` or `deinit`. Call `reset` before the next run.
    pub fn run(configuration: *Configuration, file_name: []const u8, source: []const u8) error{Failed}!void {
        try configuration.start();
        const module = try configuration.evaluator.evaluate(file_name, source);
        try configuration.check_project();
        const index = module.find("main") orelse return;
        // A name from `load` is not exported.
        configuration.defines_main = module.is_exported[index] and module.globals[index].as(alondra.object.Function) != null;
    }

    /// Runs the files as `run` does, and then calls a function of the first one. The fields of the struct `arguments`, or
    /// the entries of an `alondra.Dict([]const u8, alondra.Value)`, are the arguments of the function. When one is missing,
    /// unknown or of the wrong type, no code runs, and the kind of the failure is `arguments`.
    pub fn call(configuration: *Configuration, file_name: []const u8, source: []const u8, function: []const u8, arguments: anytype) error{Failed}!void {
        try configuration.start();
        _ = try configuration.evaluator.evaluate_and_call(file_name, source, function, arguments);
        try configuration.check_project();
    }

    fn check_project(configuration: *Configuration) error{Failed}!void {
        if (!configuration.needs_project) return;
        project.check(&configuration.resources, &configuration.evaluator) catch |err| return configuration.evaluator.explain(err);
    }

    /// Forgets the last run, and keeps the memory for the next one. No text or slice from the last run is valid after this.
    /// This also forgets each type that the program gave to `define_type`.
    pub fn reset(configuration: *Configuration) void {
        configuration.evaluator.reset();
        configuration.defines_main = false;
        configuration.cloud_config_mistake = .{};
        configuration.linux_kernel_mistake = .{};
        configuration.resources.clear();
        configuration.images.clear();
        configuration.isos.clear();
        configuration.disks.clear();
    }

    /// The number of all images that the files declared: OCI images, ISO images and disk images.
    pub fn images_count(configuration: *const Configuration) usize {
        return configuration.images.entries.items.len + configuration.isos.entries.items.len + configuration.disks.entries.items.len;
    }

    /// Forgets the last run as `reset` does, and gives the next one what AWS has for the data sources. That run must have the
    /// same files and the same arguments. `answers` must stay valid until the next `reset`.
    pub fn reset_with_answers(configuration: *Configuration, answers: []const Answer) void {
        configuration.reset();
        configuration.resources.providers.aws.answers = answers;
    }

    fn start(configuration: *Configuration) error{Failed}!void {
        std.debug.assert(configuration.resources.entries.items.len == 0);
        std.debug.assert(configuration.resources.providers.aws.accounts.items.len == 0);
        std.debug.assert(configuration.images.entries.items.len == 0);
        std.debug.assert(configuration.isos.entries.items.len == 0);
        std.debug.assert(configuration.disks.entries.items.len == 0);
        configuration.define() catch |err| return configuration.evaluator.explain(err);
    }

    /// What the check of castor that refused the files knows about the mistake. Null when the failure comes from alondra.
    pub fn mistake(configuration: *const Configuration) ?*const Mistake {
        for ([_]*const Mistake{ &configuration.resources.mistake, &configuration.resources.secrets.mistake, &configuration.images.mistake, &configuration.isos.mistake, &configuration.disks.mistake, &configuration.cloud_config_mistake, &configuration.linux_kernel_mistake }) |kept| {
            if (kept.is_kept) return kept;
        }
        return null;
    }

    fn define(configuration: *Configuration) alondra.Error!void {
        const evaluator = &configuration.evaluator;
        try evaluator.define("struct", alondra.struct_constructor());
        try evaluator.define("regex", try alondra.create_regex(evaluator));
        try evaluator.define_type(alondra.RegexMatch);
        try cidr_functions.define(evaluator);
        try cloud_config.define(evaluator, &configuration.cloud_config_mistake);
        try configuration.resources.masked_texts.define(evaluator);
        try configuration.resources.secrets.define(evaluator);
        try configuration.images.define(evaluator);
        try linux_kernel.define(evaluator, &configuration.linux_kernel_mistake);
        try configuration.isos.define(evaluator);
        try configuration.disks.define(evaluator);
        // `aws.image` takes the type of a disk image.
        try aws.define(evaluator, &configuration.resources);
        try coreweave.define(evaluator, &configuration.resources);
        try redfish.define(evaluator, &configuration.resources);
        try adoption.define(evaluator, &configuration.resources);
        try project.define(evaluator, &configuration.resources);
    }
};
