//! Writes what a comparison found, with the values in the notation of the files. It leaves out each resource that is the
//! same at AWS. json_show.zig also writes what each resource waits for.
const std = @import("std");
const alondra = @import("alondra");
const change_lines = @import("change_lines.zig");
const comparison_module = @import("resources/aws/comparison.zig");
const location_module = @import("resources/aws/location.zig");
const plan = @import("plan.zig");
const resource = @import("resources/resource.zig");
const resource_list = @import("resources/resource_list.zig");
const show = @import("show.zig");
const show_data_source = @import("show_data_source.zig");
const uikit = @import("uikit");

const Account = location_module.Account;
const Canvas = uikit.Canvas;
const Comparison = comparison_module.Comparison;
const Configuration = @import("configuration.zig").Configuration;
const DataSource = @import("resources/aws/data_source.zig").DataSource;
const Error = uikit.Error;
const Handle = alondra.Handle;
const Location = location_module.Location;
const Printer = show.Printer;
const ResourceList = resource_list.ResourceList;
const State = comparison_module.State;
const Usage = @import("request_limiter.zig").RequestLimiter.Usage;
const VisibleText = uikit.VisibleText;
const Writer = std.Io.Writer;

pub const Options = struct {
    /// The width of the terminal, or null when the output has none.
    columns: ?usize = null,
    /// The requests that the comparison needed.
    usage: Usage = .{},

    /// A wide terminal gets no longer lines, because a person would lose the line between its two sides.
    fn width(options: Options) usize {
        return @min(options.columns orelse 84, 84);
    }
};

/// Writes a block for each account and region of AWS, one for CoreWeave, and one for Redfish. `comparison` is the result of a run with the resources of
/// `configuration`.
pub fn show_comparison(configuration: *const Configuration, comparison: *const Comparison, terminal: std.Io.Terminal, options: Options) Error!void {
    var blocks: Blocks = .{ .configuration = configuration, .comparison = comparison, .canvas = .{ .terminal = terminal }, .options = options };
    // When everything is the same, a person must see in which accounts and regions.
    try blocks.write_places(if (blocks.is_all_same()) Blocks.write_place_name else Blocks.write_place);
    if (blocks.has_block) try blocks.canvas.end_line();
    try write_summary(blocks.canvas, comparison, options.width(), blocks.is_all_same());
    if (plan.count_actions(comparison.states.items).get(.replace) > 0) try blocks.canvas.write(.quiet, "Resources that depend on a replaced one are not marked yet\n");
    try show_data_source.write_read(.{ .resources = &configuration.resources, .canvas = blocks.canvas });
    try write_usage(blocks.canvas, options.usage);
}

/// Writes how many requests the comparison needed, and why it cannot be faster. Each line fits in 80 columns.
fn write_usage(canvas: Canvas, usage: Usage) Error!void {
    if (usage.requests == 0) return;
    try canvas.print(.quiet, "{d} {s} to AWS", .{ usage.requests, if (usage.requests == 1) "request" else "requests" });
    if (usage.slowest_operation) |operation| {
        const seconds = usage.seconds();
        try canvas.print(.quiet, "\nAt least {d} {s}: castor uses half of the limit of {s}", .{ seconds, if (seconds == 1) "second" else "seconds", operation });
    }
    try canvas.end_line();
}

/// Writes the counts that are not zero. With colors, a bar above them shows the share of each one.
fn write_summary(canvas: Canvas, comparison: *const Comparison, columns: usize, is_all_same: bool) Error!void {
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
    if (is_all_same) parts[0].style = .success;
    try (uikit.Shares{ .parts = parts[0..parts_len], .columns = columns, .is_success = is_all_same }).write(canvas);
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

/// The resources of one block. All the resources of CoreWeave have one block, because castor compares none of them yet. Those of
/// Redfish have one too, because a BMC has no account and no region.
const BlockPlace = union(resource.Provider) { aws: Location, coreweave, redfish };

const Blocks = struct {
    configuration: *const Configuration,
    comparison: *const Comparison,
    canvas: Canvas,
    options: Options,
    has_block: bool = false,
    /// Whether the block of the place has its heading.
    has_heading: bool = false,
    /// Whether the last resource has more lines below its first one. An empty line follows them.
    has_details: bool = false,

    /// Calls the function for each account, each region, CoreWeave and Redfish.
    fn write_places(blocks: *Blocks, write: *const fn (*Blocks, BlockPlace) Error!void) Error!void {
        const providers = &blocks.configuration.resources.providers;
        for (providers.aws.accounts.items, 0..) |_, account_index| {
            const account: Handle(Account) = .{ .index = @intCast(account_index) };
            try write(blocks, .{ .aws = .{ .account = account } });
            for (providers.aws.regions.items, 0..) |region, region_index| {
                if (region.account.index == account_index) try write(blocks, .{ .aws = .{ .account = account, .region = .{ .index = @intCast(region_index) } } });
            }
        }
        try write(blocks, .coreweave);
        try write(blocks, .redfish);
    }

    /// Whether each resource is the same, and castor did all of its checks.
    fn is_all_same(blocks: *const Blocks) bool {
        if (blocks.comparison.undeclared.items.len > 0 or blocks.configuration.resources.unchecked.items.len > 0) return false;
        for (blocks.comparison.states.items) |state| {
            if (state.outcome() != .same) return false;
        }
        return true;
    }

    /// Writes the data sources of a place and its resources that are not the same, and nothing when there are none.
    fn write_place(blocks: *Blocks, place: BlockPlace) Error!void {
        blocks.has_heading = false;
        const resources = &blocks.configuration.resources;
        try blocks.write_data_sources(place);
        for (resources.entries.items, blocks.comparison.states.items, 0..) |*entry, state, index| {
            if (state.outcome() == .same and !show_data_source.has_unchecked(resources, index)) continue;
            switch (entry.resource) {
                inline else => |declared| if (is_in_place(resources, declared, place)) try blocks.write_declared(place, index, declared, state),
            }
        }
        if (place == .aws) try blocks.write_undeclared(place);
    }

    /// Writes the heading of a place and its data sources, and nothing when the files have nothing there.
    fn write_place_name(blocks: *Blocks, place: BlockPlace) Error!void {
        const resources = &blocks.configuration.resources;
        const follows_lines = blocks.has_heading;
        blocks.has_heading = false;
        try blocks.write_data_sources(place);
        if (blocks.has_heading) return;
        for (resources.entries.items) |entry| {
            const is_here = switch (entry.resource) {
                inline else => |declared| is_in_place(resources, declared, place),
            };
            if (!is_here) continue;
            if (follows_lines) try blocks.canvas.end_line();
            blocks.has_block = true;
            return blocks.write_heading(place);
        }
        blocks.has_heading = follows_lines;
    }

    /// Writes a line for each data source of a region. castor only reads it, so the line has no changes.
    fn write_data_sources(blocks: *Blocks, place: BlockPlace) Error!void {
        if (place != .aws) return;
        const region = place.aws.region orelse return;
        for (blocks.configuration.resources.providers.aws.data_sources.items) |*source| {
            if (source.region.index != region.index or !show_data_source.is_named(source)) continue;
            try blocks.start_resource(place, false);
            try blocks.write_data_source(source);
        }
    }

    fn write_data_source(blocks: *const Blocks, source: *const DataSource) Error!void {
        const canvas = blocks.canvas;
        const resources = &blocks.configuration.resources;
        try canvas.write(.plain, " ");
        try canvas.write(.quiet, show_data_source.mark);
        try canvas.write(.plain, " ");
        try show_data_source.write_match(.{ .resources = resources, .canvas = canvas }, source);
        var counter: uikit.ColumnCounter = .{};
        try show_data_source.write_match(.{ .resources = resources, .canvas = .plain(&counter.writer) }, source);
        try write_location(canvas, blocks.options.width(), 3 + counter.columns, location_of(&source.trace));
        try canvas.end_line();
    }

    fn write_declared(blocks: *Blocks, place: BlockPlace, index: usize, declared: anytype, state: State) Error!void {
        const resources = &blocks.configuration.resources;
        const entry = &resources.entries.items[index];
        const sign: Sign = .of(state);
        try blocks.start_resource(place, sign == .different or sign == .replaced or show_data_source.has_unchecked(resources, index));
        try blocks.write_resource(.{
            .sign = sign,
            .function = @tagName(entry.resource),
            .name = show.name_of(declared),
            .id = if (state == .found) state.found.id else null,
            .location = location_of(&entry.trace),
        }, declared);
        if (state == .found) try blocks.write_differences(declared, state);
        for (resources.unchecked.items) |unchecked| {
            if (unchecked.resource != index) continue;
            try change_lines.start_detail(blocks.canvas, sign.style());
            try show_data_source.write_check(.{ .resources = resources, .canvas = blocks.canvas }, unchecked);
        }
    }

    fn write_undeclared(blocks: *Blocks, place: BlockPlace) Error!void {
        for (blocks.comparison.undeclared.items) |undeclared| {
            const region = place.aws.region orelse return;
            if (undeclared.region.index != region.index) continue;
            try blocks.start_resource(place, false);
            try blocks.write_resource(.{ .sign = .undeclared, .function = undeclared.function, .name = undeclared.name, .id = undeclared.id }, {});
        }
    }

    /// Writes what stands before a resource: the heading when it is the first one of the place, or an empty line.
    fn start_resource(blocks: *Blocks, place: BlockPlace, has_details: bool) Error!void {
        const canvas = blocks.canvas;
        if (!blocks.has_heading) {
            if (blocks.has_block) try canvas.end_line();
            try blocks.write_heading(place);
            try canvas.end_line();
        } else if (has_details or blocks.has_details) try canvas.end_line();
        blocks.has_block = true;
        blocks.has_heading = true;
        blocks.has_details = has_details;
    }

    fn write_resource(blocks: *const Blocks, line: ResourceLine, declared: anytype) Error!void {
        try line.write(.{ .resources = &blocks.configuration.resources, .canvas = blocks.canvas }, blocks.options.width(), declared);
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

    fn write_differences(blocks: *const Blocks, declared: anytype, state: State) Error!void {
        const differences = state.found.differences;
        const lines: change_lines.ChangeLines = .{
            .printer = .{ .resources = &blocks.configuration.resources, .canvas = blocks.canvas },
            .comparison = blocks.comparison,
            .id = state.found.id,
            .style = Sign.of(state).style(),
            .name_columns = change_lines.columns_of_names(declared, differences),
            .columns = if (blocks.canvas.has_colors()) blocks.options.width() else show.line_columns,
        };
        for (differences) |difference| try lines.write_difference(declared, difference);
    }
};

/// The first line of a resource: `~ aws.vpc web  vpc-0a1b2c3d`.
const ResourceLine = struct {
    sign: Sign,
    function: []const u8,
    /// Null for a resource that has none, such as a route.
    name: ?[]const u8,
    id: ?[]const u8,
    /// Where the files declare it, or null when they do not. A terminal has it on the right side.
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
            var counter: uikit.ColumnCounter = .{};
            try write_key(.{ .resources = printer.resources, .canvas = .plain(&counter.writer) }, declared);
            try write_key(.{ .resources = printer.resources, .canvas = canvas.in_style(.name) }, declared);
            columns += counter.columns;
        }
        if (line.id) |id| {
            try canvas.print(.quiet, "  {f}", .{VisibleText{ .text = id }});
            columns += 2 + uikit.columns_in(id, .line);
        }
        if (line.location) |location| try write_location(canvas, width, columns, location);
        try canvas.end_line();
    }
};

/// Where the files declare it.
fn location_of(trace: *const alondra.StackTrace) uikit.Position {
    const position = trace.call(0).position;
    return .{ .file = position.file, .line = position.line };
}

/// Writes the file and the line after `columns`. A terminal has them on the right side.
fn write_location(canvas: Canvas, width: usize, columns: usize, location: uikit.Position) Error!void {
    const columns_of_location = uikit.columns_in(location.file, .line) + @as(usize, @intCast(std.fmt.count(":{d}", .{location.line})));
    const spare_columns = if (canvas.has_colors()) width -| (columns + columns_of_location) else 0;
    try canvas.terminal.writer.splatByteAll(' ', @max(2, spare_columns));
    try canvas.print(.quiet, "{f}:{d}", .{ VisibleText{ .text = location.file }, location.line });
}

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
    const provider = comptime resource.provider_of(@TypeOf(declared));
    if (comptime provider != .aws) return place == provider;
    return place == .aws and std.meta.eql(resource.place_of(resources, declared).?.aws, place.aws);
}

/// Writes which resource AWS has twice, after `error.SameNameTwice`.
pub fn show_same_name(configuration: *const Configuration, same_name: Comparison.SameName, writer: *Writer) Error!void {
    switch (configuration.resources.entries.items[same_name.index].resource) {
        inline else => |declared, tag| try show.title_of(@tagName(tag), declared).write(.plain(writer)),
    }
    try writer.print(" is two resources at AWS, {f} and {f}. Remove the tag castor:project from one of them", .{
        VisibleText{ .text = same_name.ids[0] }, VisibleText{ .text = same_name.ids[1] },
    });
}

/// Writes which resource of another file has the same project, after `error.OtherFile`. The caller knows the path of this file, and
/// adds it.
pub fn show_other_file(configuration: *const Configuration, other: Comparison.OtherFile, writer: *Writer) Error!void {
    const resources = &configuration.resources;
    const title: uikit.Title = .{ .kind = other.function, .name = other.name };
    try title.write(.plain(writer));
    try writer.print(" {f} in {s} is of the project {s}, but its tag castor:source has the path of another file", .{ VisibleText{ .text = other.id }, resources.get(other.region).name, resources.project.?.name });
}

/// Writes why castor cannot adopt a resource, after `error.AdoptionRefused`.
pub fn show_refused_adoption(configuration: *const Configuration, refused: Comparison.RefusedAdoption, writer: *Writer) Error!void {
    const resources = &configuration.resources;
    const adoption = resources.adoptions.items[refused.index];
    const position = adoption.trace.call(0).position;
    const id: VisibleText = .{ .text = adoption.id };
    try writer.print("{f}:{d}:{d} adopts {f} as ", .{ VisibleText{ .text = position.file }, position.line, position.column, id });
    switch (resources.entries.items[adoption.index].resource) {
        inline else => |declared, tag| try show.title_of(@tagName(tag), declared).write(.plain(writer)),
    }
    switch (refused.reason) {
        .no_resource => try writer.writeAll(", but the region has no such resource with this ID"),
        .other_account => |owner| try writer.print(", but it belongs to the account {f}, and only that account can manage it", .{VisibleText{ .text = owner }}),
        .other_name => |name| try writer.print(", but its tag castor:name is \"{f}\". Another configuration can manage it", .{VisibleText{ .text = name }}),
        .other_project => |owner| try writer.print(", but its tag castor:project is \"{f}\", so another project manages it", .{VisibleText{ .text = owner.project }}),
        .other_declared => |name| try writer.print(", but it is \"{f}\" in the files already, by its name at AWS", .{VisibleText{ .text = name }}),
        .other_file => try writer.writeAll(", but its tag castor:source has the path of another file"),
        .other_id => |other| try writer.print(", but {f} has this name in the project already", .{VisibleText{ .text = other }}),
    }
}
