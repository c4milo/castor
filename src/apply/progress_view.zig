//! Writes how far `castor apply` is, for a person: a line for each resource that AWS has already or that has ended, and a live part below
//! them with those that castor still works on. It knows no terminal and no clock, so `src/cli/` gives it the width and the time.
const std = @import("std");
const apply_module = @import("apply.zig");
const creation = @import("../resources/aws/creation.zig");
const location_module = @import("../resources/aws/location.zig");
const resource_label = @import("../resource_label.zig");
const resource_module = @import("../resources/resource.zig");
const ResourceList = @import("../resources/resource_list.zig").ResourceList;
const uikit = @import("uikit");

const Apply = apply_module.Apply;
const Canvas = uikit.Canvas;
const Counts = apply_module.Counts;
const Error = uikit.Error;
const Status = apply_module.Status;
const VisibleText = uikit.VisibleText;

/// Writes a time such as `1h 2m 3s`.
const Duration = struct {
    ms: u64,

    pub fn format(duration: Duration, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const seconds = duration.ms / 1000;
        if (seconds >= 3600) try writer.print("{d}h ", .{seconds / 3600});
        if (seconds >= 60) try writer.print("{d}m ", .{seconds / 60 % 60});
        try writer.print("{d}s", .{seconds % 60});
    }
};

/// The columns of a run. They stay the same from its start to its end.
pub const Layout = struct {
    label_columns: usize,
    /// Zero when one place has all the resources.
    place_columns: usize,
    has_accounts: bool,

    pub fn init(resources: *const ResourceList, apply: *const Apply) Layout {
        var layout: Layout = .{ .label_columns = 0, .place_columns = 0, .has_accounts = false };
        var first: ?location_module.Location = null;
        var has_places = false;
        for (0..apply.items.len) |index| {
            layout.label_columns = @max(layout.label_columns, resource_label.columns_of(resources, index));
            const location = location_of(resources, index);
            const start = first orelse location;
            first = start;
            if (location.account.index != start.account.index) layout.has_accounts = true;
            if (location.region.?.index != start.region.?.index) has_places = true;
        }
        layout.label_columns = @min(layout.label_columns, label_columns_max);
        if (!has_places) return layout;
        for (0..apply.items.len) |index| layout.place_columns = @max(layout.place_columns, layout.columns_of_place(resources, index));
        return layout;
    }

    fn columns_of_place(layout: Layout, resources: *const ResourceList, index: usize) usize {
        var counter: uikit.ColumnCounter = .{};
        // A `ColumnCounter` cannot fail.
        layout.write_place(resources, index, .plain(&counter.writer)) catch unreachable;
        return counter.columns;
    }

    fn write_place(layout: Layout, resources: *const ResourceList, index: usize, canvas: Canvas) Error!void {
        const location = location_of(resources, index);
        if (layout.has_accounts) try canvas.print(.quiet, "{f} › ", .{VisibleText{ .text = resources.get(location.account).name }});
        try canvas.write(.place, resources.get(location.region.?).name);
    }
};

/// A label longer than this moves only the rest of its own line.
const label_columns_max = 40;

/// Each type that castor compares has a region, and `find_refusal` refuses the other ones.
fn location_of(resources: *const ResourceList, index: usize) location_module.Location {
    return switch (resources.entries.items[index].resource) {
        inline else => |declared| resource_module.place_of(resources, declared).?.aws,
    };
}

pub const ProgressView = struct {
    resources: *const ResourceList,
    apply: *const Apply,
    layout: Layout,
    canvas: Canvas,
    started_ms: u64 = 0,

    /// The end of the run repeats a failure that has more lines than this below it.
    const lines_below_max = 10;
    const bar_columns = 24;
    const spinner = [_][]const u8{ "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" };

    /// Writes a line for each account and region that has resources, and then one for each resource that AWS has already.
    pub fn write_start(view: ProgressView) Error!void {
        for (view.resources.providers.aws.regions.items, 0..) |region, index| try view.write_region_start(region, index);
        try view.canvas.end_line();
        for (view.apply.items, 0..) |item, index| if (item.status == .same) try view.write_ended(index, true);
    }

    fn write_region_start(view: ProgressView, region: location_module.Region, index: usize) Error!void {
        const counts = view.count_in_region(index);
        if (counts.existing + counts.creates + counts.waits == 0) return;
        const account = view.resources.get(region.account);
        try view.canvas.print(.name, "AWS › {f}", .{VisibleText{ .text = account.name }});
        try view.canvas.print(.quiet, " {s} › ", .{account.id});
        try view.canvas.write(.place, region.name);
        if (counts.creates > 0) try view.canvas.print(.plain, "   {d} to create", .{counts.creates});
        if (counts.waits > 0) try view.canvas.print(.plain, "{s}{d} to finish", .{ if (counts.creates > 0) ", " else "   ", counts.waits });
        try view.canvas.end_line();
    }

    /// `waits` counts those of an earlier run that castor finishes.
    const RegionCounts = struct { existing: usize = 0, creates: usize = 0, waits: usize = 0 };

    fn count_in_region(view: ProgressView, region: usize) RegionCounts {
        var counts: RegionCounts = .{};
        for (view.apply.items, 0..) |item, index| {
            if (location_of(view.resources, index).region.?.index != region) continue;
            const count = if (item.status == .same) &counts.existing else if (view.apply.work_of(index).was_there) &counts.waits else &counts.creates;
            count.* += 1;
        }
        return counts;
    }

    /// Writes the line of a resource that AWS has already or that has ended, and below it why castor did not finish it. It writes nothing
    /// for a resource that castor did not create after the run ended, because the totals count those. The result on the standard output
    /// has no times, so that two runs give the same text.
    pub fn write_ended(view: ProgressView, index: usize, has_time: bool) Error!void {
        const item = &view.apply.items[index];
        if (item.status == .not_created) return;
        const look = look_of(item.status);
        const id = view.id_of(index);
        try view.write_label(index, look.mark, look.style);
        try view.write_status(words_of(item.status), look.style, has_time or id != null or item.status == .failed);
        if (has_time) try view.write_duration(item.duration_ms() orelse 0);
        if (id) |text| try view.canvas.print(.quiet, "  {f}", .{VisibleText{ .text = text }});
        if (item.status == .failed) {
            const position = view.resources.entries.items[index].trace.call(0).position;
            try view.canvas.print(.quiet, "  {f}:{d}", .{ VisibleText{ .text = position.file }, position.line });
        }
        try view.canvas.end_line();
        try view.write_reasons(index);
    }

    /// Writes the running resources, the bar and the counts. The text ends with a line end. It writes `rows` lines or
    /// fewer, and nothing when the bar and the counts do not fit.
    pub fn write_live(view: ProgressView, now_ms: u64, rows: usize) Error!void {
        const counts = view.apply.counts();
        const is_stopping = view.apply.is_stopping;
        const fixed_rows = @as(usize, 3) + @intFromBool(is_stopping);
        if (rows < fixed_rows) return;
        var spare_rows = rows - fixed_rows;
        // Without the line of a resource above it, the lines of `write_start` already end with an empty line.
        if (view.apply.ended.items.len + counts.get(.same) > 0) try view.canvas.end_line();
        for (view.apply.items, 0..) |item, index| {
            if (item.status != .running or spare_rows == 0) continue;
            spare_rows -= 1;
            try view.write_running(index, now_ms);
        }
        try view.write_bar(counts, now_ms);
        try view.canvas.print(.quiet, " {d} running, {d} {s}", .{ counts.get(.running), counts.get(.waiting), if (is_stopping) "not started" else "waiting" });
        if (counts.get(.failed) > 0) try view.canvas.print(.failure, ", {d} failed", .{counts.get(.failed)});
        try view.canvas.end_line();
        if (!is_stopping) return;
        try view.canvas.write(.warning, " Stopping: castor creates nothing more. Ctrl-C again ends it at once");
        try view.canvas.end_line();
    }

    /// Writes the same in one line, for an output that is no terminal.
    pub fn write_wait(view: ProgressView, now_ms: u64) Error!void {
        const counts = view.apply.counts();
        try view.canvas.print(.plain, "castor still works after {f}: {d} running", .{ Duration{ .ms = now_ms - view.started_ms }, counts.get(.running) });
        var is_first = true;
        for (view.apply.items, 0..) |item, index| {
            if (item.status != .running) continue;
            try view.canvas.write(.plain, if (is_first) " (" else ", ");
            is_first = false;
            try resource_label.write(view.resources, index, view.canvas);
        }
        if (!is_first) try view.canvas.write(.plain, ")");
        try view.canvas.print(.plain, ", {d} waiting\n", .{counts.get(.waiting)});
    }

    /// Writes each failure again when the lines of other resources have moved one of them away.
    pub fn repeat_failures(view: ProgressView) Error!void {
        const ended = view.apply.ended.items;
        for (ended, 0..) |first, position| {
            if (view.apply.items[first].status != .failed) continue;
            if (ended.len - position <= lines_below_max) return;
            try view.canvas.end_line();
            for (ended[position..]) |index| if (view.apply.items[index].status == .failed) try view.write_ended(index, true);
            return;
        }
    }

    /// Writes the count of each status. `undeclared` is how many resources the project has at AWS that the files do not declare.
    pub fn write_total(view: ProgressView, undeclared: usize, duration_ms: ?u64) Error!void {
        const counts = view.apply.counts();
        for ([_]Status{ .created, .ready, .failed, .skipped, .stopped, .not_created, .same }) |status| {
            if (counts.get(status) == 0 and status != .created) continue;
            if (status != .created) try view.canvas.write(.plain, ", ");
            try view.canvas.print(if (counts.get(status) > 0) look_of(status).style else .plain, "{d} {s}", .{ counts.get(status), words_of(status) });
        }
        if (undeclared > 0) try view.canvas.print(.plain, ", {d} not declared", .{undeclared});
        if (duration_ms) |ms| try view.canvas.print(.quiet, "   {f}", .{Duration{ .ms = ms }});
        try view.canvas.end_line();
        if (counts.get(.stopped) + counts.get(.not_created) > 0) {
            if (counts.get(.failed) > 0) try view.canvas.write(.plain, "Correct what failed. ");
            try view.canvas.write(.plain, "Run castor apply again to create the rest\n");
        }
        if (undeclared > 0) try view.canvas.write(.quiet, "castor deletes nothing. castor apply --dry-run lists what the files do not declare\n");
    }

    fn write_label(view: ProgressView, index: usize, mark: []const u8, style: uikit.Style) Error!void {
        const writer = view.canvas.terminal.writer;
        try view.canvas.write(style, mark);
        try view.canvas.write(.plain, " ");
        try resource_label.write(view.resources, index, view.canvas);
        try writer.splatByteAll(' ', view.layout.label_columns -| resource_label.columns_of(view.resources, index));
        if (view.layout.place_columns == 0) return;
        try view.canvas.write(.plain, "  ");
        try view.layout.write_place(view.resources, index, view.canvas);
        try writer.splatByteAll(' ', view.layout.place_columns - view.layout.columns_of_place(view.resources, index));
    }

    /// The columns of `unchanged` and `finishing`, the longest words.
    const status_columns = 9;

    fn write_status(view: ProgressView, words: []const u8, style: uikit.Style, has_more: bool) Error!void {
        try view.canvas.write(.plain, "  ");
        try view.canvas.write(style, words);
        if (has_more) try view.canvas.terminal.writer.splatByteAll(' ', status_columns -| words.len);
    }

    /// Writes two spaces, and then the time with its end at the same column as others of less than 10 minutes.
    fn write_duration(view: ProgressView, ms: u64) Error!void {
        var buffer: [32]u8 = undefined;
        // The hours of a `u64` have 13 digits at most.
        const text = std.fmt.bufPrint(&buffer, "{f}", .{Duration{ .ms = ms }}) catch unreachable;
        try view.canvas.print(.quiet, "  {s:>6}", .{text});
    }

    fn write_running(view: ProgressView, index: usize, now_ms: u64) Error!void {
        const work = view.apply.work_of(index);
        try view.write_label(index, spinner[now_ms / 100 % spinner.len], .place);
        try view.write_status(if (work.was_there) "finishing" else "creating", .plain, true);
        try view.write_duration(now_ms - view.apply.items[index].started_ms.?);
        const upload = if (work.step == .upload) work.upload else null;
        const blocks_in_mib = (1 << 20) / creation.disk_block_bytes;
        if (upload) |one| try view.canvas.print(.plain, "  sent {d} of {d} MiB", .{ one.sent / blocks_in_mib, std.math.divCeil(u32, one.total, blocks_in_mib) catch unreachable });
        if (delay_of(work.*)) |delay| try view.canvas.print(.plain, "  {s}", .{delay});
        try view.canvas.end_line();
    }

    fn write_bar(view: ProgressView, counts: Counts, now_ms: u64) Error!void {
        const total = view.apply.items.len - counts.get(.same);
        const done = view.apply.ended.items.len;
        const columns = bar_columns * done / @max(total, 1);
        try view.canvas.write(.plain, " ");
        for (0..bar_columns) |column| try view.canvas.write(if (column < columns) .success else .quiet, if (column < columns) "━" else "─");
        try view.canvas.print(.plain, "  {d} of {d}", .{ done, total });
        try view.canvas.print(.quiet, "   {f}\n", .{Duration{ .ms = now_ms - view.started_ms }});
    }

    fn write_reasons(view: ProgressView, index: usize) Error!void {
        const item = &view.apply.items[index];
        const work = view.apply.work_of(index);
        if (work.failure) |failure| {
            try view.canvas.print(.plain, "    {f}", .{VisibleText{ .text = failure.message }});
            if (failure.code.len > 0) try view.canvas.print(.quiet, " ({f})", .{VisibleText{ .text = failure.code }});
            try view.canvas.end_line();
            if (failure.help.len > 0) try view.canvas.print(.plain, "    {f}\n", .{VisibleText{ .text = failure.help }});
            if (failure.ends_region) try view.canvas.print(.plain, "    castor creates nothing more in {s}, because each other request would fail too\n", .{view.resources.get(location_of(view.resources, index).region.?).name});
        }
        if (item.status == .skipped) {
            try view.canvas.write(.plain, "    It needs ");
            try resource_label.write(view.resources, item.cause, view.canvas);
            try view.canvas.write(.plain, ", which failed\n");
        }
        if (note_of(view.apply, index)) |note| try view.canvas.print(.plain, "    {s}\n", .{note});
    }

    fn id_of(view: ProgressView, index: usize) ?[]const u8 {
        const states = view.apply.comparison.states.items;
        return if (states[index] == .found) states[index].found.id else null;
    }
};

const unknown_note = "castor does not know whether AWS made it. Run castor apply again, which looks for it first";

/// What a person must know about a resource that castor did not finish, beside the reason of AWS.
pub fn note_of(apply: *const Apply, index: usize) ?[]const u8 {
    const status = apply.items[index].status;
    const work = apply.work_of(index);
    if (status == .skipped and work.earlier_create_s != null) return unknown_note;
    if (status != .failed and status != .stopped) return null;
    if (work.has_other_source) return null;
    // After a failure, castor has looked for some minutes already, so the create can be over.
    const is_open = work.lost_answer != null and apply.work_list.open_creates != null and status == .stopped;
    if (work.earlier_create_s != null or is_open) return unknown_note;
    if (work.lost_answer != null) return "castor does not know whether AWS made it. Wait some minutes, and then run castor apply again, which looks for it";
    if (work.is_gone) return "The next castor apply creates a new one";
    if (!work.is_created) return null;
    const resource = apply.resources.entries.items[index].resource;
    if (creation.needs_attributes(resource)) return "AWS has it, but without all its arguments. castor cannot change it yet, so the next castor apply refuses the file. Set the arguments with the AWS CLI, or delete the resource";
    if (work.step == .upload) return upload_note_of(work);
    return if (creation.is_slow(resource)) "AWS still makes it. The next castor apply waits for it" else "AWS has it. The next castor apply uses it";
}

fn upload_note_of(work: *const creation.Work) []const u8 {
    // AWS refuses a block after the end of the upload, and a request can get no answer.
    const has_error = work.error_deadline_ms != null or work.step_deadline_ms != null;
    if (has_error and creation.can_have_ended(work)) return "castor does not know whether AWS has the whole disk. The next castor apply checks the snapshot";
    return "The snapshot does not have the whole disk. The next castor apply sends the whole disk";
}

/// A status in the line of a resource, and in the totals.
fn words_of(status: Status) []const u8 {
    return switch (status) {
        .same => "unchanged",
        .not_created => "not created",
        else => @tagName(status),
    };
}

const Look = struct { mark: []const u8, style: uikit.Style };

fn look_of(status: Status) Look {
    return switch (status) {
        .created, .ready => .{ .mark = "✓", .style = .success },
        .failed => .{ .mark = "✗", .style = .failure },
        .skipped => .{ .mark = "-", .style = .warning },
        .stopped, .not_created => .{ .mark = "■", .style = .warning },
        .same, .waiting, .running => .{ .mark = "=", .style = .quiet },
    };
}

/// Why a resource takes longer than usual. The spinner says the rest.
fn delay_of(work: apply_module.Work) ?[]const u8 {
    if (work.is_throttled) return "waits for the request limit of AWS";
    if (work.earlier_create_s != null) return "an earlier run sent its create, so castor looks for it";
    return if (work.lost_answer != null) "got no answer, so castor looks for it" else null;
}

test "a duration has hours, minutes and seconds" {
    for ([_]struct { u64, []const u8 }{ .{ 999, "0s" }, .{ 61_000, "1m 1s" }, .{ 3_600_000, "1h 0m 0s" } }) |case| {
        var buffer: [16]u8 = undefined;
        try std.testing.expectEqualStrings(case[1], try std.fmt.bufPrint(&buffer, "{f}", .{Duration{ .ms = case[0] }}));
    }
}
