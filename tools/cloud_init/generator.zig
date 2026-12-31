//! Writes the Zig types of `cloud_config`, and the page with their fields, from the schema of cloud-init:
//! `zig build cloud-init-types`.
const std = @import("std");
const overrides_module = @import("overrides.zig");
const schema_module = @import("schema.zig");
const document = @import("document.zig");
const TypeWriter = @import("type_writer.zig").TypeWriter;

const Io = std.Io;

const schema_bytes_max = 4 << 20;
const usage = "usage: generator <schema.json> <types.zig> <page.md>\n";
const overrides: overrides_module.Overrides = @import("overrides.zon");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 4) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    const cwd: Io.Dir = .cwd();
    const text = try cwd.readFileAlloc(init.io, arguments[1], arena, .limited(schema_bytes_max));
    const root = (try std.json.parseFromSliceLeaky(std.json.Value, arena, text, .{})).object;
    var schema: schema_module.Schema = .{
        .arena = arena,
        .definitions = root.get("$defs").?.object,
        .lookup = .{ .arena = arena, .overrides = overrides },
    };
    _ = try schema.read(root);
    const records = schema.records.values();

    var types: Io.Writer.Allocating = .init(arena);
    var type_writer: TypeWriter = .{ .arena = arena, .writer = &types.writer };
    try type_writer.write_file(records, overrides.version);
    const tree: std.zig.Ast = try .parse(arena, try types.toOwnedSliceSentinel(0), .zig);
    if (tree.errors.len > 0) return error.InvalidZig;
    try cwd.writeFile(init.io, .{ .sub_path = arguments[2], .data = try tree.renderAlloc(arena) });

    var page: Io.Writer.Allocating = .init(arena);
    try document.write(&page.writer, records, &type_writer.choices, overrides.version);
    try cwd.writeFile(init.io, .{ .sub_path = arguments[3], .data = page.written() });
}
