//! `castor apply` for the resources of AWS: it compares them with those of an emulator, and creates what is missing. It holds the lock of
//! the state from before the comparison to the end. apply_state.zig has the state.
const std = @import("std");
const ApplyState = @import("apply_state.zig").ApplyState;
const aws_commands = @import("aws_commands.zig");
const AwsClient = @import("io").aws_client.AwsClient;
const castor = @import("castor");
const LiveArea = @import("live_area.zig").LiveArea;
const stop_signals = @import("stop_signals.zig");
const terminal_width = @import("terminal_width.zig");

const Apply = castor.apply.Apply;
const Io = std.Io;
const Writer = std.Io.Writer;

/// How often castor draws the live part, and looks for Ctrl-C.
const frame_ms = 100;
/// How often castor says that it still works, in an output that is no terminal.
const wait_line_ms = 60_000;

/// Returns whether AWS has all that the files declare.
pub fn run(inputs: aws_commands.Inputs) !bool {
    if (try refuse_other_providers(inputs)) return false;
    var state: ApplyState = undefined;
    if (!try state.open(inputs)) return false;
    defer state.close();
    var connection: aws_commands.Connection = undefined;
    if (!try connection.open(inputs)) return false;
    defer connection.close();
    if (!try state.open_bucket(&connection.client)) return false;
    defer state.free();
    return create_missing(inputs, &connection, &state);
}

fn create_missing(inputs: aws_commands.Inputs, connection: *aws_commands.Connection, state: *ApplyState) !bool {
    const started_s = state.now_s();
    const is_compared = try connection.compare();
    state.end_comparison();
    if (!is_compared) return false;
    const gpa = inputs.init.gpa;
    const configuration = inputs.file_run.configuration;
    const resources = &configuration.resources;
    if (castor.apply.find_refusal(resources, inputs.comparison)) |refusal| {
        var reason: Writer.Allocating = .init(gpa);
        defer reason.deinit();
        try castor.apply.write_refusal(resources, refusal, &reason.writer);
        return inputs.reporter.refuse_command(reason.written());
    }
    var run_id: [castor.creation.run_id_len]u8 = undefined;
    try inputs.init.io.randomSecure(&run_id);
    var work_list: castor.creation.WorkList = try .init(gpa, resources, run_id);
    defer work_list.deinit(gpa);
    if (!try state.read_creates(started_s)) return false;
    defer if (state.open_creates) |*creates| creates.deinit(gpa);
    work_list.open_creates = if (state.open_creates) |*creates| creates else null;
    var creator: castor.creation.Creator(*AwsClient) = .{
        .reader = .{ .comparison = inputs.comparison, .resources = resources, .client = &connection.client },
        .crypto = inputs.crypto,
        .work_list = &work_list,
    };
    var apply: Apply = undefined;
    try apply.init(gpa, &creator);
    defer apply.deinit(gpa);
    var progress: Progress = try .start(inputs, &apply);
    progress.finish();
    // Without this, the next run only looks some minutes for what AWS never made.
    if (state.open_creates) |*creates| creates.save() catch {};
    try progress.write_result();
    const counts = apply.counts();
    return counts.get(.created) + counts.get(.ready) + counts.get(.same) == resources.entries.items.len;
}

/// castor applies the changes of one provider in each run.
fn refuse_other_providers(inputs: aws_commands.Inputs) !bool {
    for (inputs.file_run.configuration.resources.entries.items) |entry| switch (entry.resource) {
        inline else => |declared, tag| if (comptime castor.provider_of(@TypeOf(declared)) != .aws) {
            _ = try inputs.reporter.refuse_command("castor cannot change " ++ @tagName(tag) ++ " in a file that names an account of AWS yet. Put the resources of AWS into a file of their own, or give --dry-run to compare all of them");
            return true;
        },
    };
    return false;
}

/// Runs the creates, and shows them on the standard error. A failure to show them does not stop the creates, because the result on the
/// standard output has all of them.
const Progress = struct {
    inputs: aws_commands.Inputs,
    apply: *Apply,
    started_ms: u64,
    /// The resources of `apply.ended` that castor has shown.
    shown: usize = 0,
    next_wait_line_ms: u64,
    is_live: bool,
    /// Whether castor cannot write to the standard error.
    is_broken: bool = false,
    layout: castor.ProgressLayout,
    area: LiveArea = .{ .writer = undefined },
    buffer: [buffer_bytes]u8 = undefined,
    drawing: [buffer_bytes]u8 = undefined,

    const buffer_bytes = 32 << 10;

    fn start(inputs: aws_commands.Inputs, apply: *Apply) !Progress {
        const io = inputs.init.io;
        const is_text = inputs.reporter.json == null;
        const is_dumb = std.mem.eql(u8, inputs.init.environ_map.get("TERM") orelse "dumb", "dumb");
        const is_live = is_text and !is_dumb and try Io.File.stderr().isTty(io);
        // The next drawing replaces the line, so it has no line end there.
        if (is_live) stop_signals.text = "Stopping. Ctrl-C again ends castor at once";
        if (is_text and !is_live) stop_signals.text = "castor: stopping. It creates nothing more, and finishes what AWS has already. Ctrl-C again ends it at once\n";
        stop_signals.handle();
        const now = now_ms(io);
        return .{
            .inputs = inputs,
            .apply = apply,
            .started_ms = now,
            .next_wait_line_ms = now + wait_line_ms,
            .is_live = is_live,
            .layout = .init(&inputs.file_run.configuration.resources, apply),
        };
    }

    fn finish(progress: *Progress) void {
        const io = progress.inputs.init.io;
        if (progress.apply.counts().get(.waiting) == 0) {
            _ = progress.apply.poll(progress.started_ms);
            return;
        }
        progress.show(progress.started_ms, .first);
        while (true) {
            const now = now_ms(io);
            if (stop_signals.came()) progress.apply.stop();
            const next_ms = progress.apply.poll(now) orelse break;
            progress.show(now, .middle);
            wait_until(io, next_ms) catch progress.apply.stop();
        }
        progress.show(now_ms(io), .last);
    }

    const Part = enum { first, middle, last };

    fn show(progress: *Progress, now: u64, part: Part) void {
        if (progress.is_broken) return;
        progress.write_part(now, part) catch {
            progress.is_broken = true;
        };
    }

    fn write_part(progress: *Progress, now: u64, part: Part) !void {
        const io = progress.inputs.init.io;
        var stderr = Io.File.stderr().writerStreaming(io, &progress.buffer);
        const writer = &stderr.interface;
        if (progress.inputs.reporter.json != null) {
            try progress.write_lines(writer);
            return writer.flush();
        }
        const size = terminal_width.find_size(io, .stderr());
        progress.area.writer = writer;
        if (progress.is_live) try progress.area.clear(size.columns);
        const view = progress.view_on(.{ .writer = writer, .mode = progress.inputs.reporter.stderr_mode });
        if (part == .first) try view.write_start();
        const ended = progress.apply.ended.items;
        while (progress.shown < ended.len) : (progress.shown += 1) try view.write_ended(ended[progress.shown], true);
        if (part == .last) {
            try view.repeat_failures();
            try view.canvas.end_line();
            try view.write_total(progress.inputs.comparison.undeclared.items.len, now - progress.started_ms);
        } else if (progress.is_live) try progress.draw(now, size) else if (now >= progress.next_wait_line_ms) {
            progress.next_wait_line_ms = now + wait_line_ms;
            try view.write_wait(now);
        }
        try writer.flush();
    }

    fn draw(progress: *Progress, now: u64, size: terminal_width.Size) !void {
        var writer: Writer = .fixed(&progress.drawing);
        const view = progress.view_on(.{ .writer = &writer, .mode = progress.inputs.reporter.stderr_mode });
        // Names that are too long for the memory leave this drawing out.
        view.write_live(now, @min(size.rows -| 1, LiveArea.lines_max)) catch return;
        try progress.area.draw(writer.buffered(), size.columns);
    }

    /// Writes a JSON line for each resource that has ended since the last call.
    fn write_lines(progress: *Progress, writer: *Writer) !void {
        const lines = progress.lines_on(writer);
        const ended = progress.apply.ended.items;
        while (progress.shown < ended.len) : (progress.shown += 1) try lines.write_result(ended[progress.shown], "progress", true);
    }

    fn view_on(progress: *const Progress, terminal: Io.Terminal) castor.ProgressView {
        return .{ .resources = &progress.inputs.file_run.configuration.resources, .apply = progress.apply, .layout = progress.layout, .canvas = .{ .terminal = terminal }, .started_ms = progress.started_ms };
    }

    fn lines_on(progress: *const Progress, writer: *Writer) castor.ResultLines {
        var json = progress.inputs.reporter.json.?;
        json.writer = writer;
        return .{ .json = json, .configuration = progress.inputs.file_run.configuration, .apply = progress.apply };
    }

    /// Writes the result in the order of the files. A person who sees the progress in the same place has it already.
    fn write_result(progress: *const Progress) !void {
        const reporter = progress.inputs.reporter;
        const undeclared = progress.inputs.comparison.undeclared.items.len;
        if (reporter.json) |json| return progress.lines_on(json.writer).write_all(undeclared);
        if (progress.shown > 0 and !progress.is_broken and progress.has_one_output()) return;
        const view = progress.view_on(reporter.output);
        for (progress.apply.items, 0..) |item, index| {
            if (item.status != .same) try view.write_ended(index, false);
        }
        try view.write_total(undeclared, null);
    }

    /// Whether the standard output and the standard error are both a terminal, or the same file or pipe.
    fn has_one_output(progress: *const Progress) bool {
        const io = progress.inputs.init.io;
        if (progress.inputs.reporter.output_columns != null) return Io.File.stderr().isTty(io) catch false;
        const output = Io.File.stdout().stat(io) catch return false;
        const errors = Io.File.stderr().stat(io) catch return false;
        // Two files of two disks can have the same number, but not at the same time too.
        return output.inode == errors.inode and output.kind == errors.kind and std.meta.eql(output.ctime, errors.ctime);
    }
};

/// Waits for one frame at most.
fn wait_until(io: Io, time_ms: u64) !void {
    const wait_ms = @min(time_ms -| now_ms(io), frame_ms);
    if (wait_ms > 0) try io.sleep(.fromMilliseconds(@intCast(wait_ms)), .awake);
}

fn now_ms(io: Io) u64 {
    return @intCast(Io.Clock.awake.now(io).toMilliseconds());
}
