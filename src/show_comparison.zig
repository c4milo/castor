//! Writes what a comparison found, and what each resource waits for, with the values in the notation of the files. It leaves
//! out each resource that is the same at AWS.
const std = @import("std");
const alondra = @import("alondra");
const change_lines = @import("change_lines.zig");
const comparison_module = @import("resources/aws/comparison.zig");
const location_module = @import("resources/aws/location.zig");
const OrderLines = @import("order_lines.zig").OrderLines;
const plan = @import("plan.zig");
const resource = @import("resources/resource.zig");
const resource_list = @import("resources/resource_list.zig");
const show = @import("show.zig");
const uikit = @import("uikit");

const Account = location_module.Account;
const Canvas = uikit.Canvas;
const Comparison = comparison_module.Comparison;
const Configuration = @import("configuration.zig").Configuration;
const Error = uikit.Error;
const Handle = alondra.Handle;
const Location = location_module.Location;
const Printer = show.Printer;
const ResourceList = resource_list.ResourceList;
const State = comparison_module.State;
const VisibleText = uikit.VisibleText;
const Writer = std.Io.Writer;

pub const Options = struct {
    /// Whether each resource has its file and line.
    shows_locations: bool = false,
    /// The width of the terminal, or null when the output has none.
    columns: ?usize = null,

    /// A wide terminal gets no longer lines, because a person would lose the line between its two sides.
    fn width(options: Options) usize {
        return @min(options.columns orelse 84, 84);
    }
};

/// Writes a block for each account and region of AWS, and one for CoreWeave. `comparison` is the result of a run with the resources of
/// `configuration`.
pub fn show_comparison(configuration: *const Configuration, comparison: *const Comparison, terminal: std.Io.Terminal, options: Options) Error!void {
    var blocks: Blocks = .{ .configuration = configuration, .comparison = comparison, .canvas = .{ .terminal = terminal }, .options = options };
    try blocks.write_places(Blocks.write_place);
    // A person must see which accounts and regions are the same.
    if (!blocks.has_block) try blocks.write_places(Blocks.write_place_name);
    if (blocks.has_block) try blocks.canvas.end_line();
    try write_summary(blocks.canvas, comparison, options.width());
    if (plan.count_actions(comparison.states.items).get(.replace) > 0) try blocks.canvas.write(.quiet, "castor does not show yet which resources inside a replaced one need a replacement too\n");
}

/// Writes the counts that are not zero. With colors, a bar above them shows the share of each one.
fn write_summary(canvas: Canvas, comparison: *const Comparison, columns: usize) Error!void {
    var counts: std.EnumArray(Sign, usize) = .initFill(0);
    var stops: usize = 0;
    for (comparison.states.items) |state| {
        counts.getPtr(.of(state)).* += 1;
        stops += @intFromBool(Sign.of(state) == .different and needs_stop(state.found.differences));
    }
    counts.set(.undeclared, comparison.undeclared.items.len);
    var parts: [counts.values.len]uikit.Shares.Part = undefined;
    var parts_len: usize = 0;
    for (std.enums.values(Sign)) |sign| {
        if (counts.get(sign) == 0) continue;
        parts[parts_len] = .{ .count = counts.get(sign), .mark = sign.mark(), .words = sign.words(), .style = sign.style(), .is_dashed = sign == .not_compared };
        if (sign == .different and stops > 0) parts[parts_len].note = .{ .count = stops, .words = if (stops == 1) "needs a stop" else "need a stop" };
        parts_len += 1;
    }
    if (parts_len == 0) return canvas.write(.plain, "castor compared nothing, because the files declare no resource\n");
    // castor compared everything, and found no difference.
    const is_success = parts_len == 1 and counts.get(.same) > 0;
    if (is_success) parts[0].style = .success;
    try (uikit.Shares{ .parts = parts[0..parts_len], .columns = columns, .is_success = is_success }).write(canvas);
}

fn needs_stop(differences: []const comparison_module.Difference) bool {
    for (differences) |difference| {
        if (difference.change == .while_stopped) return true;
    }
    return false;
}

/// What castor found for a resource. The summary has the counts in this order.
const Sign = enum {
    same,
    different,
    replaced,
    missing,
    undeclared,
    not_compared,

    fn of(state: State) Sign {
        const action = plan.action_of(state) orelse return if (state == .not_compared) .not_compared else .same;
        return switch (action) {
            .create => .missing,
            .change => .different,
            .replace => .replaced,
        };
    }

    fn words(sign: Sign) []const u8 {
        return switch (sign) {
            .different => "to change",
            .replaced => "to replace",
            .missing => "new",
            .undeclared => "not declared",
            .not_compared => "not compared",
            .same => "the same",
        };
    }

    fn style(sign: Sign) uikit.Style {
        return switch (sign) {
            .different => .warning,
            .replaced => .failure,
            .missing => .success,
            .undeclared => .notice,
            .not_compared, .same => .quiet,
        };
    }

    /// A character that says the same as the color, for an output without colors.
    fn mark(sign: Sign) []const u8 {
        return switch (sign) {
            .different => "~",
            .replaced => "±",
            .missing => "+",
            .undeclared => "?",
            .not_compared => "·",
            .same => "=",
        };
    }
};

/// The resources of one block. castor compares nothing of CoreWeave yet, so all of its resources have one block.
const BlockPlace = union(resource.Provider) { aws: Location, coreweave };

const Blocks = struct {
    configuration: *const Configuration,
    comparison: *const Comparison,
    canvas: Canvas,
    options: Options,
    has_block: bool = false,
    /// Whether the block of the place has its heading.
    has_heading: bool = false,
    /// Whether the last resource is different or replaced. An empty line follows it.
    has_details: bool = false,

    /// Calls the function for each account, each region and CoreWeave.
    fn write_places(blocks: *Blocks, comptime write: fn (*Blocks, BlockPlace) Error!void) Error!void {
        const providers = &blocks.configuration.resources.providers;
        for (providers.aws.accounts.items, 0..) |_, account_index| {
            const account: Handle(Account) = .{ .index = @intCast(account_index) };
            try write(blocks, .{ .aws = .{ .account = account } });
            for (providers.aws.regions.items, 0..) |region, region_index| {
                if (region.account.index == account_index) try write(blocks, .{ .aws = .{ .account = account, .region = .{ .index = @intCast(region_index) } } });
            }
        }
        try write(blocks, .coreweave);
    }

    /// Writes the resources of a place that are not the same, and nothing when there are none.
    fn write_place(blocks: *Blocks, place: BlockPlace) Error!void {
        blocks.has_heading = false;
        const resources = &blocks.configuration.resources;
        for (resources.entries.items, blocks.comparison.states.items) |*entry, state| {
            if (state.outcome() == .same) continue;
            switch (entry.resource) {
                inline else => |declared| if (is_in_place(resources, declared, place)) try blocks.write_declared(place, entry, declared, state),
            }
        }
        if (place == .aws) try blocks.write_undeclared(place);
    }

    /// Writes only the heading of a place, and nothing when the files declare no resource there.
    fn write_place_name(blocks: *Blocks, place: BlockPlace) Error!void {
        const resources = &blocks.configuration.resources;
        for (resources.entries.items) |entry| {
            const is_here = switch (entry.resource) {
                inline else => |declared| is_in_place(resources, declared, place),
            };
            if (!is_here) continue;
            blocks.has_block = true;
            return blocks.write_heading(place);
        }
    }

    fn write_declared(blocks: *Blocks, place: BlockPlace, entry: anytype, declared: anytype, state: State) Error!void {
        const position = entry.trace.call(0).position;
        try blocks.write_resource(place, .{
            .sign = .of(state),
            .function = @tagName(entry.resource),
            .name = show.name_of(declared),
            .id = if (state == .found) state.found.id else null,
            .location = if (blocks.options.shows_locations) .{ .file = position.file, .line = position.line } else null,
        }, declared);
        if (state == .found) try blocks.write_differences(declared, state);
        if (plan.action_of(state) == null) return;
        try (OrderLines{
            .printer = .{ .resources = &blocks.configuration.resources, .canvas = blocks.canvas },
            .dependencies = entry.dependencies,
            .states = blocks.comparison.states.items,
            .style = Sign.of(state).style(),
            .columns = blocks.detail_columns(),
        }).write();
    }

    fn write_undeclared(blocks: *Blocks, place: BlockPlace) Error!void {
        for (blocks.comparison.undeclared.items) |undeclared| {
            const region = place.aws.region orelse return;
            if (undeclared.region.index != region.index) continue;
            try blocks.write_resource(place, .{ .sign = .undeclared, .function = undeclared.function, .name = undeclared.name, .id = undeclared.id }, {});
        }
    }

    /// Writes the heading that the resource is the first one of, and then the line of the resource.
    fn write_resource(blocks: *Blocks, place: BlockPlace, line: ResourceLine, declared: anytype) Error!void {
        const canvas = blocks.canvas;
        const has_details = line.sign == .different or line.sign == .replaced;
        if (!blocks.has_heading) {
            if (blocks.has_block) try canvas.end_line();
            try blocks.write_heading(place);
            try canvas.end_line();
        } else if (has_details or blocks.has_details) try canvas.end_line();
        blocks.has_block = true;
        blocks.has_heading = true;
        blocks.has_details = has_details;
        try line.write(.{ .resources = &blocks.configuration.resources, .canvas = canvas }, blocks.options.width(), declared);
    }

    /// Writes a line such as `AWS › production 111122223333 › us-east-1`. With colors, a rule fills the rest of it.
    fn write_heading(blocks: *const Blocks, place: BlockPlace) Error!void {
        const canvas = blocks.canvas;
        const resources = &blocks.configuration.resources;
        const provider = std.meta.activeTag(place).title();
        var columns = provider.len;
        try canvas.write(.name, provider);
        if (place == .aws) {
            const account = resources.get(place.aws.account);
            try canvas.write(.quiet, " › ");
            try canvas.print(.name, "{f}", .{VisibleText{ .text = account.name }});
            try canvas.print(.quiet, " {s}", .{account.id});
            columns += 3 + uikit.columns_in(account.name, .line) + 1 + account.id.len;
            if (place.aws.region) |region| {
                const name = resources.get(region).name;
                try canvas.write(.quiet, " › ");
                try canvas.write(.place, name);
                columns += 3 + name.len;
            }
        }
        if (canvas.has_colors()) {
            try canvas.write(.plain, " ");
            for (columns + 1..@max(columns + 1, blocks.options.width())) |_| try canvas.write(.quiet, "─");
        }
        try canvas.end_line();
    }

    /// The width for the lines below a resource.
    fn detail_columns(blocks: *const Blocks) usize {
        return if (blocks.canvas.has_colors()) blocks.options.width() else show.line_columns;
    }

    fn write_differences(blocks: *const Blocks, declared: anytype, state: State) Error!void {
        const differences = state.found.differences;
        const lines: change_lines.ChangeLines = .{
            .printer = .{ .resources = &blocks.configuration.resources, .canvas = blocks.canvas },
            .comparison = blocks.comparison,
            .id = state.found.id,
            .style = Sign.of(state).style(),
            .name_columns = change_lines.columns_of_names(declared, differences),
            .columns = blocks.detail_columns(),
        };
        for (differences) |difference| try lines.write_difference(declared, difference);
    }
};

/// The first line of a resource: `~ aws_vpc web  vpc-0a1b2c3d`.
const ResourceLine = struct {
    sign: Sign,
    function: []const u8,
    /// Null for a resource that has none, such as a route.
    name: ?[]const u8,
    id: ?[]const u8,
    /// Where the files declare it, or null to leave this out. A terminal has it on the right side.
    location: ?uikit.Position = null,

    /// `declared` is the resource, or a value without fields for one that the files do not declare.
    fn write(line: ResourceLine, printer: Printer, width: usize, declared: anytype) Error!void {
        const canvas = printer.canvas;
        try canvas.write(.plain, " ");
        try canvas.write(line.sign.style(), line.sign.mark());
        try canvas.write(.plain, " ");
        try canvas.write(.kind_reference, line.function);
        var columns = 3 + line.function.len;
        if (line.name) |name| {
            try canvas.write(.plain, " ");
            try canvas.print(.name, "{f}", .{VisibleText{ .text = name }});
            columns += 1 + uikit.columns_in(name, .line);
        }
        if (comptime has_only_key(@TypeOf(declared))) {
            var counter: std.Io.Writer.Discarding = .init(&.{});
            try write_key(.{ .resources = printer.resources, .canvas = .plain(&counter.writer) }, declared);
            try write_key(.{ .resources = printer.resources, .canvas = canvas.in_style(.name) }, declared);
            columns += @intCast(counter.fullCount());
        }
        if (line.id) |id| {
            try canvas.print(.quiet, "  {f}", .{VisibleText{ .text = id }});
            columns += 2 + uikit.columns_in(id, .line);
        }
        if (line.location) |location| {
            columns += uikit.columns_in(location.file, .line) + @as(usize, @intCast(std.fmt.count(":{d}", .{location.line})));
            const spare_columns = if (canvas.has_colors()) width -| columns else 0;
            try canvas.terminal.writer.splatByteAll(' ', @max(2, spare_columns));
            try canvas.print(.quiet, "{f}:{d}", .{ VisibleText{ .text = location.file }, location.line });
        }
        try canvas.end_line();
    }
};

/// Whether the resource has no name, such as a route. What it connects then identifies it.
fn has_only_key(comptime Declared: type) bool {
    return Declared != void and resource_list.name_field(Declared) == null and @hasDecl(Declared, "key");
}

/// Writes what identifies a resource without a name: ` public, 0.0.0.0/0`.
fn write_key(printer: Printer, declared: anytype) Error!void {
    const canvas = printer.canvas;
    var is_first = true;
    inline for (@TypeOf(declared).key.fields) |name| {
        const value = @field(declared, name);
        const has_value = if (@typeInfo(@TypeOf(value)) == .optional) value != null else true;
        if (has_value) {
            try canvas.write(.plain, if (is_first) " " else ", ");
            is_first = false;
            try write_key_value(printer, name, if (@typeInfo(@TypeOf(value)) == .optional) value.? else value);
        }
    }
}

fn write_key_value(printer: Printer, name: []const u8, value: anytype) Error!void {
    const Value = @TypeOf(value);
    if (@typeInfo(Value) == .@"struct" and @hasDecl(Value, "is_handle")) {
        if (show.name_of(printer.resources.get(value))) |target| return printer.canvas.print(.plain, "{f}", .{VisibleText{ .text = target }});
        return printer.write_value(value);
    }
    if (Value == []const u8) return printer.canvas.print(.plain, "{f}", .{VisibleText{ .text = value }});
    // A number or a boolean alone says nothing.
    try printer.canvas.print(.plain, "{s} ", .{name});
    try printer.write_value(value);
}

fn is_in_place(resources: *const ResourceList, declared: anytype, place: BlockPlace) bool {
    if (comptime resource.provider_of(@TypeOf(declared)) == .coreweave) return place == .coreweave;
    return place == .aws and std.meta.eql(resource.place_of(resources, declared).?.aws, place.aws);
}

/// Writes which resource AWS has twice, after `error.SameNameTwice`.
pub fn show_same_name(configuration: *const Configuration, same_name: Comparison.SameName, writer: *Writer) Error!void {
    switch (configuration.resources.entries.items[same_name.index].resource) {
        inline else => |declared, tag| try show.title_of(@tagName(tag), declared).write(.plain(writer)),
    }
    try writer.print(" is two resources at AWS, {f} and {f}. Remove the tag castor:name from one of them", .{
        VisibleText{ .text = same_name.ids[0] }, VisibleText{ .text = same_name.ids[1] },
    });
}
