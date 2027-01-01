//! Explains a failure: what alondra knows about it, what the check of castor kept, and the lines of the file.
const std = @import("std");
const alondra = @import("alondra");
const encrypted_secret = @import("builtin/encrypted_secret.zig");
const hidden_strings = @import("hidden_strings.zig");
const limits = @import("limits.zig");
const masked_calls = @import("masked_calls.zig");
const masked_messages = @import("masked_messages.zig");
const Mistake = @import("mistake.zig").Mistake;
const message_parts = @import("message_parts.zig");
const MessageParts = message_parts.MessageParts;
const secret_arguments = @import("secret_arguments.zig");
const uikit = @import("uikit");
const value_finder = @import("value_finder.zig");

const Allocator = std.mem.Allocator;
const Canvas = uikit.Canvas;
const Range = alondra.Range;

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
        const files: Files = .{ .sources = report.sources, .hidden = try report.hide_secrets(arena) };
        const mistakes = try arena.alloc(Found, @max(failure.type_errors.len, 1));
        for (failure.type_errors, 0..) |*found, index| {
            const is_hidden = files.has_masked_name(.of(found, found.message));
            mistakes[index] = try report.explain(arena, files, if (is_hidden) .hidden(found) else .of(found, found.message));
        }
        if (failure.type_errors.len == 0) {
            mistakes[0] = if (files.has_masked_text(failure))
                try report.without_mistake().explain(arena, files, .hidden(failure))
            else
                try report.explain(arena, files, .of(failure, failure.message()));
            mistakes[0].shown.calls = try calls_of(arena, failure.calls());
        }
        return mistakes;
    }

    /// Copies of the files without their secrets. The lines of one mistake can have the secret of another one, so castor hides
    /// all of them first.
    fn hide_secrets(report: FailureReport, arena: Allocator) Allocator.Error![]const []const u8 {
        const failure = report.failure;
        const hidden = try hidden_strings.hide_in_sources(arena, report.sources);
        const files: Files = .{ .sources = report.sources, .hidden = hidden };
        for (failure.type_errors) |*found| {
            hide_secret(files, hidden, .of(found, found.message));
            hide_unquoted(files, hidden, .of(found, found.message), .type);
        }
        if (failure.type_errors.len == 0) {
            hide_secret(files, hidden, .of(failure, failure.message()));
            hide_unquoted(files, hidden, .of(failure, failure.message()), failure.kind);
        }
        return hidden;
    }

    /// Hides a text without quotes in a call of `mask`. Without them, a text such as `Bearer abc-1` is several names with a
    /// mistake in the syntax or an unknown name, so castor then hides all of the call. A mistake in the types has one wrong name.
    /// A name that runs is no text.
    fn hide_unquoted(files: Files, hidden: []const []u8, wrong: Wrong, kind: @FieldType(alondra.Failure, "kind")) void {
        const index = files.index_of(wrong.position) orelse return;
        const source = files.sources[index];
        const text = masked_calls.text_at(source, offset_of(source, wrong.position)) orelse return;
        const range: Range = switch (kind) {
            .syntax => text,
            .type => if (files.has_masked_name(wrong) and !std.mem.eql(u8, wrong.range.text(source), "(")) wrong.range else return,
            else => return,
        };
        hidden_strings.hide_text(hidden[index][range.start..range.end]);
    }

    /// Hides the secrets that only the message of a mistake shows: those in a call of a function with another name, and the value
    /// in the place of a `Secret` of a function of the file.
    fn hide_secret(files: Files, hidden: []const []u8, wrong: Wrong) void {
        const index = files.index_of(wrong.position) orelse return;
        const source = files.sources[index];
        if (encrypted_secret.is_wanted(wrong.parts)) secret_arguments.hide_value(source, wrong.find_value(source), hidden[index]);
        const function = wrong.parts.function orelse return;
        const is_parenthesis = std.mem.eql(u8, wrong.range.text(source), "(");
        const call = if (is_parenthesis) value_finder.call_at(source, wrong.range.start) else wrong.call orelse return;
        secret_arguments.hide_in_call(source, call, function, hidden[index]);
    }

    /// One mistake that castor found after the run, in the call at `position`. `parts` has the function, the reason and, for one
    /// argument, its name. `hidden` is the result of `hide_in_sources`. `is_masked` says whether the message can have a part of a
    /// masked text.
    pub fn explain_at(report: FailureReport, arena: Allocator, hidden: []const []const u8, position: alondra.Position, parts: alondra.MessageParts, is_masked: bool) Allocator.Error!Found {
        const files: Files = .{ .sources = report.sources, .hidden = hidden };
        const function = parts.function.?;
        const text = if (parts.parameter) |parameter|
            try std.fmt.allocPrint(arena, "{s}: for parameter {s}: {s}", .{ function, parameter, parts.problem })
        else
            try std.fmt.allocPrint(arena, "{s}: {s}", .{ function, parts.problem });
        const parenthesis: u32 = if (files.index_of(position)) |index| @intCast(offset_of(files.sources[index], position)) else 0;
        const wrong: Wrong = .{ .message = text, .parts = parts, .position = position, .range = .{ .start = parenthesis, .end = parenthesis + 1 }, .call = null };
        return if (is_masked) report.without_mistake().explain(arena, files, wrong.without_message()) else report.explain(arena, files, wrong);
    }

    /// Whether one of the calls is between the parentheses of a call of `mask`.
    pub fn is_any_masked(report: FailureReport, calls: []const alondra.Call) bool {
        const files: Files = .{ .sources = report.sources, .hidden = &.{} };
        return files.is_any_masked(calls);
    }

    /// The report without what a check kept, because that can have a part of the message too.
    fn without_mistake(report: FailureReport) FailureReport {
        var other = report;
        other.mistake = null;
        return other;
    }

    fn explain(report: FailureReport, arena: Allocator, files: Files, wrong: Wrong) Allocator.Error!Found {
        const text = wrong.message;
        var parts: MessageParts = if (report.refused_load) |refused| try .of_load(arena, refused.path, refused.reason) else try .split(arena, text, wrong.parts, report.mistake);
        if (report.failure.kind == .syntax and parts.help == null and files.is_in_masked_call(wrong.position)) parts.help = "Check that the text in mask() has a quote at each end, a + between two strings, and a parenthesis after it";
        var shown: uikit.ErrorMessage = .{ .text = parts.headline, .value_path = path_beside(parts), .help = parts.help };
        const position = wrong.position;
        if (position.file.len > 0) shown.place = .{ .file = position.file, .line = position.line, .column = position.column };
        const index = files.index_of(position) orelse return .{ .text = text, .parts = parts, .shown = shown };

        const source = files.sources[index];
        const call = wrong.find_call(source, parts.function);
        const marked = report.find_marked(source, wrong.range, call, parts.parameter);
        const hidden = files.hidden[index];
        const at: alondra.Position = .find(position.file, hidden, marked.start);
        shown.place = .{ .file = at.file, .line = at.line, .column = at.column };
        // An empty line says nothing alone.
        const is_empty = std.mem.trim(u8, at.source_line, " \t\r").len == 0;
        shown.excerpt = try excerpt_of(arena, hidden, at, marked, if (call) |known| known.start else if (is_empty) 0 else marked.start);
        shown.excerpt.?.note = parts.note;
        // `load` is no call, so it has no name to show.
        if (parts.function) |function| shown.title = .{ .kind = function, .name = if (call) |known| visible_name(source, hidden, known) else null };
        return .{ .text = text, .parts = parts, .shown = shown };
    }

    /// The part of the file that the carets mark. `range` is what alondra says is wrong.
    fn find_marked(report: FailureReport, source: []const u8, range: Range, call: ?Range, parameter: ?[]const u8) Range {
        if (report.refused_load != null or std.mem.startsWith(u8, report.failure.message(), message_parts.load_failure)) {
            if (value_finder.find_loaded_file(source, range.start)) |found| return found;
        }
        // Without the range of a wrong value, alondra gives the parenthesis of the call.
        if (report.failure.kind != .syntax and std.mem.eql(u8, range.text(source), "(")) return report.find_in_call(source, range.start, parameter);
        return report.find_kept_text(source, range) orelse value_finder.mark(source, call, range);
    }

    /// The argument with the wrong value, in the call at the parenthesis. alondra does not look for it when the file calls the
    /// function with another name.
    fn find_in_call(report: FailureReport, source: []const u8, parenthesis: u32, parameter: ?[]const u8) Range {
        // The name of the function is easier to see than its parenthesis.
        const name = value_finder.name_before(source, parenthesis);
        const path = parameter orelse return name;
        const call = value_finder.call_at(source, parenthesis);
        const value = value_finder.find_argument(source, call, path) orelse return name;
        // In a path such as `ingress[0].cidr_ip`, another part of the argument can have the same text.
        const text = if (std.mem.findAny(u8, path, ".[") == null) report.find_kept_text(source, value) else null;
        return text orelse value_finder.mark(source, call, value);
    }

    /// The text that the check of castor refused, when it is in the range once.
    fn find_kept_text(report: FailureReport, source: []const u8, range: Range) ?Range {
        const mistake = report.mistake orelse return null;
        return value_finder.find_text(source, range, mistake.value orelse return null);
    }
};

fn offset_of(source: []const u8, position: alondra.Position) usize {
    return hidden_strings.offset_in(source, position.source_line).? + position.column - 1;
}

/// What alondra says about one mistake.
const Wrong = struct {
    message: []const u8,
    parts: alondra.MessageParts,
    position: alondra.Position,
    range: Range,
    call: ?Range,

    /// `found` is an `alondra.Failure` or an `alondra.TypeError`.
    fn of(found: anytype, message: []const u8) Wrong {
        return .{ .message = message, .parts = found.parts(), .position = found.position, .range = found.range, .call = found.call };
    }

    /// The call of the function. A file can keep `aws.data` in a variable, so the last part of the name is enough.
    fn find_call(wrong: Wrong, source: []const u8, function: ?[]const u8) ?Range {
        const whole_name = function orelse return null;
        if (wrong.call) |known| return known;
        if (!std.mem.eql(u8, wrong.range.text(source), "(")) return null;
        const name = whole_name[if (std.mem.findScalarLast(u8, whole_name, '.')) |dot| dot + 1 else 0..];
        const written = value_finder.name_before(source, wrong.range.start).text(source);
        return if (std.mem.eql(u8, written, name)) value_finder.call_at(source, wrong.range.start) else null;
    }

    /// The wrong value. When alondra gives only the parenthesis of the call, it is the argument, or all of the call when the
    /// argument has no name there.
    fn find_value(wrong: Wrong, source: []const u8) Range {
        if (!std.mem.eql(u8, wrong.range.text(source), "(")) return wrong.range;
        const call = value_finder.call_at(source, wrong.range.start);
        const path = wrong.parts.parameter orelse return call;
        return value_finder.find_argument(source, call, path) orelse call;
    }

    /// The same mistake, without the message and its parts.
    fn hidden(found: anytype) Wrong {
        return Wrong.of(found, masked_messages.hidden_message).without_message();
    }

    fn without_message(wrong: Wrong) Wrong {
        var other = wrong;
        other.message = masked_messages.hidden_message;
        other.parts = .{ .problem = other.message };
        return other;
    }
};

/// The files of a run, and the same files without their secrets.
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
        // The messages about the limits have only numbers.
        if (failure.kind != .evaluation and failure.kind != .syntax) return false;
        if (!masked_messages.can_have_text(failure.message())) return false;
        if (files.is_in_masked_call(failure.position)) return true;
        // alondra keeps a limited number of calls, and the one of `mask` can be missing.
        if (failure.calls().len == failure.calls_storage.len and files.have_mask()) return true;
        return files.is_any_masked(failure.calls());
    }

    fn is_any_masked(files: Files, calls: []const alondra.Call) bool {
        return for (calls) |call| {
            if (files.is_in_masked_call(call.position)) break true;
        } else false;
    }

    /// Whether a file has the name `mask`, which each file that masks a text needs.
    fn have_mask(files: Files) bool {
        return for (files.sources) |source| {
            if (std.mem.find(u8, source, "mask") != null) break true;
        } else false;
    }

    /// Whether the message of a mistake in the types can have a part of the text. alondra also gives the parenthesis of `mask` as
    /// the position of its result, and then the range starts before it.
    fn has_masked_name(files: Files, wrong: Wrong) bool {
        if (!masked_messages.can_have_text(wrong.message)) return false;
        const source = files.sources[files.index_of(wrong.position) orelse return false];
        const text = masked_calls.text_at(source, offset_of(source, wrong.position)) orelse return false;
        return wrong.range.start >= text.start;
    }

    fn is_in_masked_call(files: Files, position: alondra.Position) bool {
        const source = files.sources[files.index_of(position) orelse return false];
        return masked_calls.text_at(source, offset_of(source, position)) != null;
    }
};

/// The path to the wrong value, unless the headline starts with it.
fn path_beside(parts: MessageParts) ?[]const u8 {
    const path = parts.parameter orelse return null;
    return if (std.mem.startsWith(u8, parts.headline, path)) null else path;
}

/// The name of the resource. Null when castor hides it, as in `name = mask("web")`.
fn visible_name(source: []const u8, hidden: []const u8, call: Range) ?[]const u8 {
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
