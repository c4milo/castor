//! Explains a failure: what alondra knows about it, what the check of castor kept, and the lines of the file.
const std = @import("std");
const alondra = @import("alondra");
const hidden_strings = @import("hidden_strings.zig");
const limits = @import("limits.zig");
const masked_calls = @import("masked_calls.zig");
const masked_messages = @import("masked_messages.zig");
const Mistake = @import("mistake.zig").Mistake;
const message_parts = @import("message_parts.zig");
const MessageParts = message_parts.MessageParts;
const Tokens = @import("source_tokens.zig").Tokens;
const uikit = @import("uikit");
const value_finder = @import("value_finder.zig");

const Allocator = std.mem.Allocator;
const Canvas = uikit.Canvas;
const Range = value_finder.Range;

pub const FailureReport = struct {
    failure: *const alondra.Failure,
    /// The text of each file of the run. The lines of the failure are parts of them.
    sources: []const []const u8,
    /// What a check of castor kept, when one refused a value.
    mistake: ?*const Mistake = null,
    /// The file that `load` could not read, when that is the mistake.
    refused_load: ?RefusedLoad = null,

    pub const RefusedLoad = struct { path: []const u8, reason: []const u8 };
    pub const Error = Allocator.Error || uikit.Error;

    /// One mistake in the files.
    pub const Found = struct {
        /// The message in one line.
        text: []const u8,
        parts: MessageParts,
        shown: uikit.ErrorMessage,
    };

    /// Writes each mistake for a person to read. `columns` is the width of the terminal.
    pub fn write(report: FailureReport, arena: Allocator, canvas: Canvas, columns: usize) Error!void {
        for (try report.find_mistakes(arena)) |found| try found.shown.write(canvas, columns);
        try write_total(report.failure, canvas);
        try canvas.end_line();
    }

    /// Each type error, or the one mistake of another kind. The lines of the files have no secrets.
    pub fn find_mistakes(report: FailureReport, arena: Allocator) Allocator.Error![]const Found {
        const failure = report.failure;
        // From here on, only the search for a place reads the real files.
        const files: Files = .{ .sources = report.sources, .hidden = try hidden_strings.hide_in_sources(arena, report.sources) };
        const mistakes = try arena.alloc(Found, @max(failure.type_errors.len, 1));
        for (failure.type_errors, 0..) |found, index| {
            // Only the message of a wrong enum value has a text of the file, in quotes.
            const is_hidden = std.mem.findScalar(u8, found.message, '"') != null and files.is_in_masked_call(found.position);
            mistakes[index] = try report.explain(arena, files, found.position, if (is_hidden) masked_messages.hidden_message else found.message);
        }
        if (failure.type_errors.len == 0) {
            mistakes[0] = if (files.has_masked_text(failure))
                try report.without_mistake().explain(arena, files, failure.position, masked_messages.hidden_message)
            else
                try report.explain(arena, files, failure.position, failure.message());
            mistakes[0].shown.calls = try calls_of(arena, failure.calls());
        }
        return mistakes;
    }

    /// One mistake that castor found after the run. `mistake` keeps the parts of `text`. `hidden` is the result of
    /// `hide_in_sources`.
    pub fn explain_at(report: FailureReport, arena: Allocator, hidden: []const []const u8, position: alondra.Position, text: []const u8) Allocator.Error!Found {
        return report.explain(arena, .{ .sources = report.sources, .hidden = hidden }, position, text);
    }

    /// The report without what a check kept, because that can have a part of the message too.
    fn without_mistake(report: FailureReport) FailureReport {
        var other = report;
        other.mistake = null;
        return other;
    }

    fn explain(report: FailureReport, arena: Allocator, files: Files, position: alondra.Position, text: []const u8) Allocator.Error!Found {
        const parts: MessageParts = if (report.refused_load) |refused| try .of_load(arena, refused.path, refused.reason) else try .split(arena, text, report.mistake);
        var shown: uikit.ErrorMessage = .{ .text = parts.headline, .value_path = path_beside(parts), .help = parts.help };
        if (position.file.len > 0) shown.place = .{ .file = position.file, .line = position.line, .column = position.column };
        const index = files.index_of(position) orelse return .{ .text = text, .parts = parts, .shown = shown };

        const source = files.sources[index];
        const hidden = files.hidden[index];
        const offset = hidden_strings.offset_in(source, position.source_line).? + position.column - 1;
        const call = if (parts.function) |function| value_finder.find_call(source, offset, function) else null;
        const marked = report.find_marked(source, offset, call, parts.parameter);
        const at: alondra.Position = .find(position.file, hidden, marked.start);
        shown.place = .{ .file = at.file, .line = at.line, .column = at.column };
        // An empty line says nothing alone.
        const is_empty = std.mem.trim(u8, at.source_line, " \t\r").len == 0;
        shown.excerpt = try excerpt_of(arena, hidden, at, marked, call orelse if (is_empty) 0 else marked.start);
        shown.excerpt.?.note = parts.note;
        if (call) |known| shown.title = .{ .kind = parts.function.?, .name = visible_name(source, hidden, known) };
        return .{ .text = text, .parts = parts, .shown = shown };
    }

    /// The part of the file that is wrong.
    fn find_marked(report: FailureReport, source: []const u8, offset: usize, call: ?usize, parameter: ?[]const u8) Range {
        if (report.refused_load != null or std.mem.startsWith(u8, report.failure.message(), message_parts.load_failure)) {
            if (value_finder.find_loaded_file(source, offset)) |found| return found;
        }
        if (report.mistake) |mistake| {
            if (value_finder.find_value(source, call orelse offset, mistake.steps(), mistake.value)) |found| return found;
        }
        // A mistake of a whole call is at its parenthesis, and the name before it is easier to see.
        const is_call = report.failure.kind != .syntax and offset < source.len and source[offset] == '(';
        if (!is_call) return token_at(source, offset);
        if (parameter) |path| {
            // A function such as `cidr_subnet` keeps no mistake, but its message has the name of the argument.
            const name = path[0 .. std.mem.findScalar(u8, path, '[') orelse path.len];
            if (value_finder.find_value(source, offset, &.{.{ .argument = name }}, null)) |found| return found;
        }
        return name_before(source, offset);
    }
};

/// The files of a run, and the same files without the strings that could have a secret.
const Files = struct {
    sources: []const []const u8,
    hidden: []const []const u8,

    /// The file that has the line of the position. Null for a position without a line.
    fn index_of(files: Files, position: alondra.Position) ?usize {
        if (position.line == 0) return null;
        return for (files.sources, 0..) |source, index| {
            if (hidden_strings.offset_in(source, position.source_line) != null) break index;
        } else null;
    }

    /// Whether the message can have a part of the text that a call of `mask` hides. The mistake is in the call, or in a
    /// function that the call runs.
    fn has_masked_text(files: Files, failure: *const alondra.Failure) bool {
        if (failure.kind != .evaluation or !masked_messages.can_have_text(failure.message())) return false;
        if (files.is_in_masked_call(failure.position)) return true;
        // alondra keeps a limited number of calls, and the one of `mask` can be missing.
        if (failure.calls().len == failure.calls_storage.len and files.have_mask()) return true;
        return for (failure.calls()) |call| {
            if (files.is_in_masked_call(call.position)) break true;
        } else false;
    }

    /// Whether a file has the name `mask`, which each file that masks a text needs.
    fn have_mask(files: Files) bool {
        return for (files.sources) |source| {
            if (std.mem.find(u8, source, "mask") != null) break true;
        } else false;
    }

    fn is_in_masked_call(files: Files, position: alondra.Position) bool {
        const source = files.sources[files.index_of(position) orelse return false];
        return masked_calls.is_in_call(source, hidden_strings.offset_in(source, position.source_line).? + position.column - 1);
    }
};

/// The path to the wrong value, unless the headline starts with it.
fn path_beside(parts: MessageParts) ?[]const u8 {
    const path = parts.parameter orelse return null;
    return if (std.mem.startsWith(u8, parts.headline, path)) null else path;
}

/// The name of the resource. Null when it is in a statement with a secret, because castor hides it there.
fn visible_name(source: []const u8, hidden: []const u8, call: usize) ?[]const u8 {
    const name = value_finder.find_name(source, call) orelse return null;
    const offset = hidden_strings.offset_in(source, name).?;
    return if (std.mem.eql(u8, name, hidden[offset..][0..name.len])) name else null;
}

/// The lines before the wrong value help to find it. They start at the call at most, so that they are a part of it.
fn excerpt_of(arena: Allocator, source: []const u8, at: alondra.Position, marked: Range, call: usize) Allocator.Error!uikit.SourceExcerpt {
    const lines_before: usize = @min(std.mem.countScalar(u8, source[@min(call, marked.start)..marked.start], '\n'), limits.source_lines_before_mistake);
    const lines = try arena.alloc([]const u8, lines_before + 1);
    var end = marked.start - (at.column - 1) + at.source_line.len;
    var index = lines.len;
    while (index > 0) {
        index -= 1;
        const start = if (std.mem.findScalarLast(u8, source[0..end], '\n')) |newline| newline + 1 else 0;
        lines[index] = std.mem.trimEnd(u8, source[start..end], "\r");
        end = start -| 1;
    }
    return .{
        .first_line = at.line - lines_before,
        .lines = lines,
        .marked_start = at.column - 1,
        .marked_length = marked.end - marked.start,
    };
}

/// The name of the function in a call whose parenthesis opens at `call`, or the parenthesis when no name is before it.
fn name_before(source: []const u8, call: usize) Range {
    const end = std.mem.trimEnd(u8, source[0..call], " \t").len;
    var start = end;
    while (start > 0 and (std.ascii.isAlphanumeric(source[start - 1]) or source[start - 1] == '_')) start -= 1;
    return if (start == end) .{ .start = call, .end = call + 1 } else .{ .start = start, .end = end };
}

/// The name, the string or the operator at an offset. It is one character for a bracket.
fn token_at(source: []const u8, offset: usize) Range {
    var tokens: Tokens = .{ .source = source, .position = offset };
    const token = tokens.next() orelse return .{ .start = offset, .end = offset };
    if (token.start != offset or token.kind == .newline) return .{ .start = offset, .end = offset };
    // The dot of an attribute such as `.uper`.
    const end = if (source[offset] == '.') (tokens.next() orelse token).end else token.end;
    return .{ .start = offset, .end = end };
}

fn calls_of(arena: Allocator, calls: []const alondra.Call) Allocator.Error![]const uikit.Call {
    if (calls.len < 2) return &.{};
    const shown = try arena.alloc(uikit.Call, calls.len - 1);
    for (shown, calls[0 .. calls.len - 1], calls[1..]) |*call, callee, caller| {
        call.* = .{ .function = callee.function, .place = .{ .file = caller.position.file, .line = caller.position.line, .column = caller.position.column } };
    }
    return shown;
}

fn write_total(failure: *const alondra.Failure, canvas: Canvas) uikit.Error!void {
    const total = failure.type_errors.len + failure.type_errors_omitted;
    if (total < 2) return;
    try canvas.end_line();
    try canvas.print(.name, "  {d} type errors", .{total});
    if (failure.type_errors_omitted > 0) try canvas.print(.plain, " ({d} shown)", .{failure.type_errors.len});
    try canvas.end_line();
}
