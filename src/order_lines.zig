//! Writes the resources that castor must finish before it creates or changes another one.
const std = @import("std");
const change_lines = @import("change_lines.zig");
const plan = @import("plan.zig");
const Printer = @import("show.zig").Printer;
const State = @import("resources/aws/comparison.zig").State;
const uikit = @import("uikit");

const Error = uikit.Error;

/// Writes `after aws_subnet "web-a", 2 aws_route (web.star:12)` below a resource, and nothing when it waits for none.
pub const OrderLines = struct {
    printer: Printer,
    /// The positions of the resources that this one depends on.
    dependencies: []const u32,
    /// The state of each resource of the files.
    states: []const State,
    /// The style of the vertical line beside the text.
    style: uikit.Style,
    /// The width of the output.
    columns: usize,

    const word = "after ";
    const start_columns = change_lines.indent_columns + word.len;

    pub fn write(lines: OrderLines) Error!void {
        const canvas = lines.printer.canvas;
        const printer: Printer = .{ .resources = lines.printer.resources, .canvas = canvas.in_style(.quiet) };
        var column: usize = 0;
        for (lines.dependencies, 0..) |index, position| {
            const count = lines.count_from(position);
            if (count == 0) continue;
            const columns = try lines.columns_of(index, count);
            if (column == 0) {
                try change_lines.start_detail(canvas, lines.style);
                try printer.canvas.write(.plain, word);
                column = start_columns;
            } else if (column + 2 + columns < lines.columns) {
                try printer.canvas.write(.plain, ", ");
                column += 2;
            } else {
                try printer.canvas.write(.plain, ",");
                try canvas.end_line();
                try change_lines.start_detail(canvas, lines.style);
                try canvas.terminal.writer.splatByteAll(' ', word.len);
                column = start_columns;
            }
            try write_reference(printer, index, count);
            column += columns;
        }
        if (column > 0) try canvas.end_line();
    }

    fn columns_of(lines: OrderLines, index: u32, count: usize) Error!usize {
        var counter: std.Io.Writer.Discarding = .init(&.{});
        try write_reference(.{ .resources = lines.printer.resources, .canvas = .plain(&counter.writer) }, index, count);
        return @intCast(counter.fullCount());
    }

    /// How many resources have the reference of the dependency at `position`, such as the routes of one loop. It is 0 when
    /// castor does not wait for this one, and when an earlier one has the same reference.
    fn count_from(lines: OrderLines, position: usize) usize {
        const index = lines.dependencies[position];
        if (!plan.must_wait_for(lines.states[index])) return 0;
        for (lines.dependencies[0..position]) |earlier| {
            if (lines.is_waiting_like(earlier, index)) return 0;
        }
        var count: usize = 0;
        for (lines.dependencies[position..]) |later| count += @intFromBool(lines.is_waiting_like(later, index));
        return count;
    }

    fn is_waiting_like(lines: OrderLines, other: u32, index: u32) bool {
        return plan.must_wait_for(lines.states[other]) and lines.printer.has_same_reference(index, other);
    }
};

fn write_reference(printer: Printer, index: u32, count: usize) Error!void {
    if (count > 1) try printer.canvas.print(.plain, "{d} ", .{count});
    try printer.write_entry_reference(index);
}
