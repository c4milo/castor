//! Writes what `castor apply` did with the resources of AWS, for a program to read. docs/json.md lists the members.
const std = @import("std");
const apply_module = @import("apply.zig");
const Configuration = @import("../configuration.zig").Configuration;
const json_lines = @import("../json_lines.zig");
const JsonShow = @import("../json_show.zig").JsonShow;
const note_of = @import("progress_view.zig").note_of;

const Apply = apply_module.Apply;
const Error = json_lines.Error;
const Line = json_lines.Line;

pub const ResultLines = struct {
    json: JsonShow,
    configuration: *const Configuration,
    apply: *const Apply,

    /// Writes a line for each resource that was not the same, in the order of the files, and then the summary.
    pub fn write_all(lines: ResultLines, undeclared: usize) Error!void {
        for (lines.apply.items, 0..) |item, index| {
            if (item.status != .same) try lines.write_result(index, "result", false);
        }
        const counts = lines.apply.counts();
        var line: Line = try .start(lines.json.writer, "summary");
        inline for (.{ "created", "ready", "failed", "skipped", "stopped", "not_created", "same" }) |name| try line.member(name, counts.get(@field(apply_module.Status, name)));
        try line.member("undeclared", undeclared);
        try line.end();
    }

    /// Writes the line of a resource that has ended. Only the lines of the progress have a time.
    pub fn write_result(lines: ResultLines, index: usize, kind: []const u8, has_time: bool) Error!void {
        const resources = &lines.configuration.resources;
        const item = &lines.apply.items[index];
        const work = lines.apply.work_of(index);
        const state = lines.apply.comparison.states.items[index];
        var line: Line = try .start(lines.json.writer, kind);
        try lines.json.place_heading(&line, resources, index);
        try line.member("status", item.status);
        try line.member("id", if (state == .found) state.found.id else null);
        if (work.failure) |failure| {
            try line.member("message", failure.message);
            if (failure.code.len > 0) try line.member("code", failure.code);
            if (failure.help.len > 0) try line.member("help", failure.help);
        }
        if (note_of(lines.apply, index)) |note| try line.member("note", note);
        if (item.status == .skipped) try lines.json.write_cause(&line, resources, item.cause);
        if (has_time) if (item.duration_ms()) |ms| try line.member("milliseconds", ms);
        try line.end();
    }
};
