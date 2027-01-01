//! Writes a draft as Starlark code. Each call is on one line, so that the line of a failure says which resource it is about.
//! `castor adopt` formats the code after the last check.
const std = @import("std");
const adoption = @import("../resources/adoption.zig");
const draft_module = @import("draft.zig");
const project_module = @import("../resources/project.zig");
const uikit = @import("uikit");

const Draft = draft_module.Draft;
const Resource = draft_module.Resource;
const Value = draft_module.Value;
const Writer = std.Io.Writer;

pub const Error = Writer.Error;

pub const Account = @import("../resources/aws/location.zig").Account;

/// Writes the resources of `order`, and sets their lines. Without a project, the code is a part of a file.
pub fn write(draft: *Draft, project: ?[]const u8, account: Account, writer: *Writer) Error!void {
    var source: Source = .{ .draft = draft, .writer = writer };
    if (project) |name| {
        try source.writer.print(project_module.function ++ "(name = {f})", .{literal(name)});
        try source.end_line();
    }
    try source.write_places(account);
    try source.write_lookups();
    var function: []const u8 = "";
    for (draft.order.items) |index| {
        const resource = &draft.resources.items[index];
        if (!std.mem.eql(u8, function, resource.function)) try source.end_line();
        function = resource.function;
        try source.write_resource(resource, index);
    }
    try source.write_adoptions();
}

const Source = struct {
    draft: *Draft,
    writer: *Writer,
    line: u32 = 1,

    fn end_line(source: *Source) Error!void {
        try source.writer.writeByte('\n');
        source.line += 1;
    }

    /// Names the account, and each region that has a resource in the code.
    fn write_places(source: *Source, account: Account) Error!void {
        try source.writer.print("account = aws.account(name = {f}, id = {f})", .{ literal(account.name), literal(account.id) });
        try source.end_line();
        for (source.draft.regions.items, 0..) |region, index| {
            const is_used = for (source.draft.order.items) |position| {
                if (source.draft.resources.items[position].region == index) break true;
            } else false;
            if (!is_used) continue;
            try source.writer.print("{s} = aws.region(account = account, name = {f})", .{ region.variable, literal(region.name) });
            try source.end_line();
        }
    }

    fn write_lookups(source: *Source) Error!void {
        const lookups = source.draft.lookups.items;
        if (lookups.len > 0) try source.end_line();
        for (lookups) |*lookup| {
            lookup.line = source.line;
            try source.writer.print("{s} = {s}(region = {s}, id = {f})", .{ lookup.variable, lookup.function, source.draft.regions.items[lookup.region].variable, literal(lookup.id) });
            try source.end_line();
        }
    }

    fn write_resource(source: *Source, resource: *Resource, index: u32) Error!void {
        for (source.draft.undeclared_settings.items) |setting| {
            if (setting.resource != index) continue;
            try source.writer.print("# castor has no argument for {f}, which is \"{f}\".", .{ uikit.VisibleText{ .text = setting.name }, uikit.VisibleText{ .text = setting.value } });
            try source.end_line();
        }
        resource.line = source.line;
        if (resource.variable.len > 0) try source.writer.print("{s} = ", .{resource.variable});
        try source.writer.print("{s}(", .{resource.function});
        var separator: []const u8 = "";
        if (resource.name) |name| {
            try source.writer.print("name = {f}", .{literal(name)});
            separator = ", ";
        }
        for (resource.arguments[0..resource.arguments_len]) |argument| {
            try source.writer.print("{s}{s} = ", .{ separator, argument.name });
            try source.write_value(resource, argument.value);
            separator = ", ";
        }
        if (resource.tags.len > 0) try source.write_tags(separator, resource.tags);
        try source.writer.writeByte(')');
        try source.end_line();
    }

    fn write_tags(source: *Source, separator: []const u8, tags: []const draft_module.Tag) Error!void {
        try source.writer.print("{s}tags = {{", .{separator});
        for (tags, 0..) |tag, index| try source.writer.print("{s}{f}: {f}", .{ if (index > 0) ", " else "", literal(tag.key), literal(tag.value) });
        try source.writer.writeByte('}');
    }

    fn write_value(source: *Source, resource: *const Resource, value: Value) Error!void {
        const writer = source.writer;
        switch (value) {
            .text => |text| try writer.print("{f}", .{literal(text)}),
            .boolean => |boolean| try writer.writeAll(if (boolean) "True" else "False"),
            .number => |number| try writer.print("{d}", .{number}),
            .region => try writer.writeAll(source.draft.regions.items[resource.region].variable),
            // resolve.zig has a lookup for each resource that the code does not declare.
            .reference => |id| try writer.writeAll(if (source.draft.find_declared(id)) |target| target.variable else source.draft.find_lookup(id).?.variable),
            .records => |records| try source.write_records(resource, records),
        }
    }

    fn write_records(source: *Source, resource: *const Resource, records: []const draft_module.Record) Error!void {
        const writer = source.writer;
        try writer.writeByte('[');
        for (records, 0..) |record, index| {
            try writer.print("{s}{s}(", .{ if (index > 0) ", " else "", record.function });
            for (record.arguments, 0..) |argument, position| {
                try writer.print("{s}{s} = ", .{ if (position > 0) ", " else "", argument.name });
                try source.write_value(resource, argument.value);
            }
            try writer.writeByte(')');
        }
        try writer.writeByte(']');
    }

    fn write_adoptions(source: *Source) Error!void {
        const resources = source.draft.resources.items;
        try source.end_line();
        for ([_][]const u8{
            "# These calls give the IDs of the resources. castor needs them until the first castor apply gives each",
            "# resource its tags castor:project and castor:name. After that, you can delete them.",
        }) |comment| {
            try source.writer.writeAll(comment);
            try source.end_line();
        }
        for (source.draft.order.items) |index| {
            const resource = &resources[index];
            if (!resource.needs_adopt) continue;
            resource.adopt_line = source.line;
            try source.writer.print(adoption.function ++ "(resource = {s}, id = {f})", .{ resource.variable, literal(resource.id) });
            try source.end_line();
        }
    }
};

/// Formats a text as a string of Starlark. It escapes each character that a reader of the code cannot see.
const Literal = struct {
    text: []const u8,

    pub fn format(string: Literal, writer: *Writer) Writer.Error!void {
        try writer.writeByte('"');
        var characters = (std.unicode.Utf8View.init(string.text) catch return error.WriteFailed).iterator();
        while (characters.nextCodepointSlice()) |character| try write_character(writer, character);
        try writer.writeByte('"');
    }

    fn write_character(writer: *Writer, character: []const u8) Writer.Error!void {
        const is_visible = uikit.columns_of(character) == 1;
        if (is_visible) return writer.writeAll(character);
        const codepoint = std.unicode.utf8Decode(character) catch unreachable;
        switch (codepoint) {
            '"', '\\' => try writer.print("\\{c}", .{character[0]}),
            0...0x1f, 0x7f => try writer.print("\\x{x:0>2}", .{codepoint}),
            else => if (codepoint > 0xffff) try writer.print("\\U{x:0>8}", .{codepoint}) else try writer.print("\\u{x:0>4}", .{codepoint}),
        }
    }
};

fn literal(text: []const u8) Literal {
    return .{ .text = text };
}

test "a string of the code shows each character" {
    var buffer: [128]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try writer.print("{f}", .{literal("a\"\\\n{é}\u{202e}\u{e0001}")});
    try std.testing.expectEqualStrings("\"a\\\"\\\\\\x0a{é}\\u202e\\U000e0001\"", writer.buffered());
}
