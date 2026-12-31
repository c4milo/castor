//! castor: reads Starlark files that declare the resources of a cloud account, and OCI images.
//!
//! This is the library under the program of `main.zig`. Other programs can use it too, as docs/library.md explains. It does
//! no I/O: `src/io/` does it.
const std = @import("std");
const oci_image = @import("oci_image.zig");

/// The interpreter of the files. A program needs it to name a type, such as `alondra.Failure`.
pub const alondra = @import("alondra");
/// The resources of AWS. Each field has the name of the function that declares it.
pub const AwsResource = @import("resources/aws.zig").Resource;
pub const comparison = @import("resources/comparison.zig");
pub const Comparison = comparison.Comparison;
pub const Configuration = @import("configuration.zig").Configuration;
pub const FileReader = oci_image.FileReader;
/// Hides the strings of a source line that could have a secret.
pub const hide_in_failure = @import("hidden_strings.zig").hide_in_failure;
pub const Image = oci_image.Image;
pub const ImageFiles = oci_image.ImageFiles;
/// Writes the declared resources, a comparison or a failure as JSON Lines.
pub const JsonShow = @import("json_show.zig").JsonShow;
pub const limits = @import("limits.zig");
pub const path = @import("path.zig");
/// Writes what the files declare, for a person to read.
pub const show = @import("show.zig").show;
/// Writes what differs between the files and AWS, for a person to read.
pub const show_comparison = @import("show_comparison.zig").show_comparison;
pub const show_same_name = @import("show_comparison.zig").show_same_name;
pub const VisibleText = @import("uikit").VisibleText;

/// The type of the resources that a function declares, such as `ResourceType("aws_subnet")`.
pub fn ResourceType(comptime function: []const u8) type {
    return @FieldType(@import("resources/resource.zig").Resource, function);
}

comptime {
    // stdx's C code links only together with its Zig part. No code of castor uses that part until it sends requests, so
    // this line names a function that does.
    _ = &@import("stdx").crypto.init;
}

test {
    std.testing.refAllDecls(@This());
    // No declaration here leads to the tests of these files.
    _ = @import("builtin/cidr.zig");
    _ = @import("json_lines.zig");
    _ = @import("resources/policy_document.zig");
}

test "a file can use each type of cloud-init" {
    const types = @import("builtin/cloud_init/types.zig");
    var evaluator: alondra.Evaluator = undefined;
    try evaluator.init(std.testing.allocator, .{ .heap_bytes = limits.heap_bytes, .steps_max = limits.steps_max });
    defer evaluator.deinit(std.testing.allocator);
    try evaluator.define_module("cloud_init", types.module_types);
}
