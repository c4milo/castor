//! Splits a message into its parts, such as `aws_vpc: for parameter cidr_block: got int, want str`.
const std = @import("std");
const masked_messages = @import("masked_messages.zig");
const mistake_module = @import("mistake.zig");

const find_sentence_end = mistake_module.find_sentence_end;
const Mistake = mistake_module.Mistake;

const Allocator = std.mem.Allocator;

/// The start of alondra's message for a file that `load` cannot give.
pub const load_failure = "cannot load ";

/// The first words of alondra's messages. Its other messages start with a name of the file or with a type.
const first_words = [_][]const u8{ "a", "an", "argument", "bare", "can't", "cannot", "code", "comparison", "conditional", "duplicate", "escape", "excessive", "first", "floating-point", "floored", "for", "function", "global", "got", "incomplete", "index", "integer", "invalid", "key", "keyword", "keywords", "list", "local", "missing", "more", "multiple", "name", "names", "negative", "not", "only", "original", "parameter", "positional", "repeat", "required", "return", "shift", "stack", "stray", "takes", "the", "this", "too", "truncated", "undefined", "unexpected", "unhandled", "unhashable", "unindent", "unknown", "unparenthesized", "zero" };

/// What alondra's messages say after a name of the file or a type.
const words_after_name = [_][]const u8{ "already has ", "can end ", "has no ", "needs the type ", "value is ", "value does " };

pub const MessageParts = struct {
    /// What is wrong, as a sentence.
    headline: []const u8,
    function: ?[]const u8 = null,
    /// The path to the wrong value, such as `ingress[0].cidr_ip`.
    parameter: ?[]const u8 = null,
    /// What is wrong with the value, for the place beside it.
    note: ?[]const u8 = null,
    /// How to repair it.
    help: ?[]const u8 = null,

    /// `mistake` is what a check of castor kept. Without it, alondra wrote the message.
    pub fn split(arena: Allocator, message: []const u8, mistake: ?*const Mistake) Allocator.Error!MessageParts {
        const kept = mistake orelse {
            const parts = try split_alondra(arena, message);
            return masked_messages.explain(parts, message) orelse parts;
        };
        // alondra cuts a message that is too long.
        const path_end = @min(kept.path_start + kept.path_len, message.len);
        const parameter: ?[]const u8 = if (kept.path_len > 0) message[@min(kept.path_start, path_end)..path_end] else null;
        if (kept.reason_start >= message.len) return .{ .headline = message, .function = kept.function };
        const whole = message[kept.reason_start..];
        const reason = whole[0..@min(kept.sentence_len orelse whole.len, whole.len)];
        const next = if (whole.len > reason.len + ". ".len) whole[reason.len + ". ".len ..] else null;
        return .{
            .headline = kept.headline.get() orelse try headline_of(arena, kept, parameter, reason),
            .function = kept.function,
            .parameter = parameter,
            .note = kept.note.get(),
            // A check that writes a note says there what the next sentence says.
            .help = kept.help.get() orelse if (kept.note.get() == null) next else null,
        };
    }

    fn headline_of(arena: Allocator, kept: *const Mistake, parameter: ?[]const u8, reason: []const u8) Allocator.Error![]const u8 {
        const start = kept.start;
        const path = parameter orelse return if (start == .value or start == .number) reason else start_sentence(arena, reason);
        return switch (start) {
            .value => reason,
            .word => start_sentence(arena, reason),
            .pronoun => name_subject(arena, subject_of(kept, path), reason),
            .number => std.mem.concat(arena, u8, &.{ subject_of(kept, path), " ", reason }),
        };
    }

    /// The parts of a file that `load` cannot read.
    pub fn of_load(arena: Allocator, path: []const u8, reason: []const u8) Allocator.Error!MessageParts {
        const problem, const next = split_help(reason);
        // Some reasons say only how to repair the mistake.
        if (std.mem.startsWith(u8, problem, "write ")) return .{ .headline = try std.fmt.allocPrint(arena, "castor cannot use the path {s}", .{path}), .help = try start_sentence(arena, problem) };
        return .{ .headline = try std.fmt.allocPrint(arena, "Cannot load {s}: {s}", .{ path, problem }), .help = next };
    }

    fn split_alondra(arena: Allocator, message: []const u8) Allocator.Error!MessageParts {
        // The text is that of the file, so castor changes nothing in it.
        if (std.mem.cutPrefix(u8, message, "fail: ")) |text| return .{ .headline = text };
        if (std.mem.startsWith(u8, message, load_failure)) {
            if (std.mem.cutSuffix(u8, message, ": cycle in load graph")) |start| return .{ .headline = try std.fmt.allocPrint(arena, "C{s}: it loads this file too, directly or through another file", .{start[1..]}) };
        }
        const text, const suggestion = split_suggestion(message);
        var parts: MessageParts = .{ .headline = text };
        if (suggestion) |name| parts.help = try std.fmt.allocPrint(arena, "Did you mean {s}?", .{name});
        if (split_function(text)) |function_and_rest| parts.function, parts.headline = function_and_rest;
        if (split_parameter(parts)) |path_and_reason| {
            parts.parameter, parts.headline = path_and_reason;
            if (!std.mem.startsWith(u8, parts.headline, "got ")) return parts;
            // `got int, want str` alone says too little.
            parts.note = parts.headline;
            parts.headline = try std.fmt.allocPrint(arena, "{s} has the wrong type", .{parts.parameter.?});
            return parts;
        }
        if (find_type_note(parts.headline)) |end| {
            // Such as `an element: got str, want Ingress`.
            parts.note = parts.headline[end + ": ".len ..];
            parts.headline = try std.fmt.allocPrint(arena, "{s} has the wrong type", .{parts.headline[0..end]});
        }
        if (starts_with_word(parts.headline)) parts.headline = try start_sentence(arena, parts.headline);
        return parts;
    }
};

/// Splits `aws_vpc: missing argument` after the name of the function.
fn split_function(message: []const u8) ?struct { []const u8, []const u8 } {
    const function, const rest = std.mem.cut(u8, message, ": ") orelse return null;
    // alondra writes the names of the mistakes in the same way as those of the functions.
    if (std.mem.eql(u8, function, "undefined")) return null;
    for (function) |byte| {
        // The function can be in a module, as in `aws.data.vpc`.
        if (!std.ascii.isAlphanumeric(byte) and byte != '_' and byte != '.') return null;
    }
    return if (function.len > 0) .{ function, rest } else null;
}

/// Where a text such as `an element: got str, want Ingress` says the types. A string of the file can have the same words.
fn find_type_note(text: []const u8) ?usize {
    const end = std.mem.find(u8, text, ": got ") orelse return null;
    return if (std.mem.findScalar(u8, text[0..end], '"') == null) end else null;
}

/// Splits `for parameter name: got int, want str`, which is what alondra writes after the name of a function.
fn split_parameter(parts: MessageParts) ?struct { []const u8, []const u8 } {
    if (parts.function == null) return null;
    return std.mem.cut(u8, std.mem.cutPrefix(u8, parts.headline, "for parameter ") orelse return null, ": ");
}

/// Splits `undefined: a (did you mean b?)`.
fn split_suggestion(message: []const u8) struct { []const u8, ?[]const u8 } {
    const start = std.mem.findLast(u8, message, " (did you mean ") orelse return .{ message, null };
    if (!std.mem.endsWith(u8, message, "?)")) return .{ message, null };
    return .{ message[0..start], message[start + " (did you mean ".len .. message.len - "?)".len] };
}

/// Splits after the first sentence, because the next one says what to do. The text has no value of the file.
pub fn split_help(reason: []const u8) struct { []const u8, ?[]const u8 } {
    const end = find_sentence_end(reason) orelse return .{ reason, null };
    return .{ reason[0..end], reason[end + ". ".len ..] };
}

fn start_sentence(arena: Allocator, text: []const u8) Allocator.Error![]const u8 {
    const sentence = try arena.dupe(u8, text);
    if (sentence.len > 0) sentence[0] = std.ascii.toUpper(sentence[0]);
    return sentence;
}

/// Puts the parameter in place of the first word of a reason such as `it needs enable_dns_support`.
fn name_subject(arena: Allocator, subject: []const u8, reason: []const u8) Allocator.Error![]const u8 {
    const rest = reason[std.mem.findScalar(u8, reason, ' ') orelse return reason ..];
    return std.mem.concat(arena, u8, &.{ subject, rest });
}

/// The end of a path, such as `cidr_ip` of `ingress[0].cidr_ip`. A key of a dict can have a dot in it.
fn subject_of(kept: *const Mistake, path: []const u8) []const u8 {
    const steps = kept.steps();
    if (steps.len > 0) switch (steps[steps.len - 1]) {
        .argument, .key => |name| if (std.mem.endsWith(u8, path, name)) return name,
        .index => {},
    };
    return path[if (std.mem.findScalarLast(u8, path, '.')) |dot| dot + 1 else 0..];
}

/// Whether a message of alondra starts with a word, and not with a name of the file.
fn starts_with_word(message: []const u8) bool {
    const end = std.mem.findAny(u8, message, " :") orelse return false;
    const rest = std.mem.trimStart(u8, message[end..], " ");
    for (words_after_name) |words| {
        if (std.mem.startsWith(u8, rest, words)) return false;
    }
    for (first_words) |word| {
        if (std.mem.eql(u8, message[0..end], word)) return true;
    }
    return false;
}

test "a file that load cannot give" {
    const gpa = std.testing.allocator;
    const missing: MessageParts = try .of_load(gpa, "a.star", "there is no such file");
    defer gpa.free(missing.headline);
    try std.testing.expectEqualDeep(MessageParts{ .headline = "Cannot load a.star: there is no such file" }, missing);
    const outside: MessageParts = try .of_load(gpa, "../a.star", "write a relative path");
    defer gpa.free(outside.headline);
    defer gpa.free(outside.help.?);
    try std.testing.expectEqualDeep(MessageParts{ .headline = "castor cannot use the path ../a.star", .help = "Write a relative path" }, outside);
    const cycle: MessageParts = try .split(gpa, "cannot load a.star: cycle in load graph", null);
    defer gpa.free(cycle.headline);
    try std.testing.expectEqualDeep(MessageParts{ .headline = "Cannot load a.star: it loads this file too, directly or through another file" }, cycle);
}
