//! The function `cloud_config`, which writes user data for cloud-init from typed arguments. docs/cloud_config.md explains it.
const std = @import("std");
const alondra = @import("alondra");
const checker_module = @import("checker.zig");
const json = @import("json.zig");
const types = @import("types.zig");

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Writer = std.Io.Writer;

/// cloud-init reads the text as cloud-config only with this first line.
const first_line = "#cloud-config\n";

pub fn define(evaluator: *Evaluator) Error!void {
    try evaluator.define_module("cloud_init", types.module_types);
    // The function needs nothing but its arguments, and alondra asks for a context.
    try evaluator.define_function("cloud_config", evaluator, cloud_config);
}

fn cloud_config(_: *Evaluator, evaluator: *Evaluator, arguments: types.CloudConfig) Error![]const u8 {
    const checker: checker_module.Checker = .{ .evaluator = evaluator };
    try checker.check_record(&.{}, arguments);
    var counter: Writer.Discarding = .init(&.{});
    write(&counter.writer, arguments) catch unreachable;
    const text = try evaluator.heap.allocate_array(u8, @intCast(counter.fullCount()));
    var writer: Writer = .fixed(text);
    // The first pass counted the bytes of the second.
    write(&writer, arguments) catch unreachable;
    return writer.buffered();
}

fn write(writer: *Writer, arguments: types.CloudConfig) Writer.Error!void {
    try writer.writeAll(first_line);
    try json.write(writer, arguments);
}

test {
    _ = @import("content.zig");
    _ = @import("forms.zig");
    _ = json;
}
