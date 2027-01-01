//! Makes the parts that castor shows from the parts of a message that alondra gives, and from what a check of castor kept.
const std = @import("std");
const alondra = @import("alondra");
const encrypted_secret = @import("builtin/encrypted_secret.zig");
const masked_messages = @import("masked_messages.zig");
const mistake_module = @import("mistake.zig");
const resource_module = @import("resources/resource.zig");

const find_sentence_end = mistake_module.find_sentence_end;
const Mistake = mistake_module.Mistake;

const Allocator = std.mem.Allocator;

/// The start of alondra's message for a file that `load` cannot give.
pub const load_failure = "cannot load ";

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

    /// `known` are the parts that alondra gives. `mistake` is what a check of castor kept. Without it, alondra wrote the
    /// message.
    pub fn split(arena: Allocator, message: []const u8, known: alondra.MessageParts, mistake: ?*const Mistake) Allocator.Error!MessageParts {
        const kept = mistake orelse {
            const parts = try split_alondra(arena, message, known);
            var explained = masked_messages.explain(parts, message) orelse parts;
            if (encrypted_secret.is_wanted(known)) explained.help = encrypted_secret.plain_text_help;
            return explained;
        };
        // alondra cuts a message that is too long. It then has no reason, or not even all of the path.
        if (known.problem.len == 0 or std.mem.startsWith(u8, known.problem, "for parameter ")) return .{ .headline = message, .function = known.function };
        const whole = known.problem;
        const reason = whole[0..@min(kept.sentence_len orelse whole.len, whole.len)];
        const next = if (whole.len > reason.len + ". ".len) whole[reason.len + ". ".len ..] else null;
        return .{
            .headline = kept.headline.get() orelse try headline_of(arena, kept, known.parameter, reason),
            .function = known.function,
            .parameter = known.parameter,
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

    fn split_alondra(arena: Allocator, message: []const u8, known: alondra.MessageParts) Allocator.Error!MessageParts {
        // The text is that of the file, so castor changes nothing in it.
        if (std.mem.cutPrefix(u8, message, "fail: ")) |text| return .{ .headline = text };
        if (std.mem.startsWith(u8, message, load_failure)) {
            if (std.mem.cutSuffix(u8, message, ": cycle in load graph")) |start| return .{ .headline = try std.fmt.allocPrint(arena, "C{s}: it loads this file too, directly or through another file", .{start[1..]}) };
        }
        // alondra takes `load` for the start of the problem, because it is a statement and not a function.
        if (std.mem.cutPrefix(u8, known.problem, "load: ")) |problem| return .{ .headline = problem, .function = "load" };
        var parts: MessageParts = .{ .headline = known.problem, .function = known.function };
        parts.help = try help_of(arena, message, known);
        if (starts_with_parameter(known)) {
            parts.parameter = known.parameter;
            if (!std.mem.startsWith(u8, known.problem, "got ")) return parts;
            // `got int, want str` alone says too little.
            parts.note = known.problem;
            parts.headline = try std.fmt.allocPrint(arena, "{s} has the wrong type", .{known.parameter.?});
            return parts;
        }
        if (known.mismatch != null) if (std.mem.cut(u8, known.problem, ": got ")) |subject_and_types| {
            // Such as `an element: got str, want Ingress`.
            const subject = subject_and_types[0];
            parts.note = known.problem[subject.len + ": ".len ..];
            parts.headline = try std.fmt.allocPrint(arena, "{s} has the wrong type", .{subject});
        };
        if (known.starts_with_word) parts.headline = try start_sentence(arena, parts.headline);
        return parts;
    }
};

/// The right name, when alondra or castor knows it.
fn help_of(arena: Allocator, message: []const u8, known: alondra.MessageParts) Allocator.Error!?[]const u8 {
    if (std.mem.cutPrefix(u8, known.problem, "undefined: ")) |name| {
        if (resource_module.name_in_module(name)) |right| return try std.fmt.allocPrint(arena, "Write {s}", .{right});
    }
    return if (known.suggestion != null) try std.fmt.allocPrint(arena, "D{s}", .{suggestion_in(message, known)}) else null;
}

/// The text such as `id you mean "Enabled"?` after the problem. The suggestion of alondra has no quotes and no dot, which show
/// that the name is a value or an attribute.
fn suggestion_in(message: []const u8, known: alondra.MessageParts) []const u8 {
    const problem_end = @intFromPtr(known.problem.ptr) + known.problem.len - @intFromPtr(message.ptr);
    return message[problem_end + " (d".len .. message.len - ")".len];
}

/// Whether the message gives the parameter before the problem, as in `for parameter name: got int, want str`. A message such
/// as `missing argument for name` has it in the problem.
fn starts_with_parameter(known: alondra.MessageParts) bool {
    const parameter = known.parameter orelse return false;
    return @intFromPtr(known.problem.ptr) == @intFromPtr(parameter.ptr) + parameter.len + ": ".len;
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
    if (kept.name_len) |len| return path[path.len -| len..];
    return path[if (std.mem.findScalarLast(u8, path, '.')) |dot| dot + 1 else 0..];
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
    const cycle: MessageParts = try .split(gpa, "cannot load a.star: cycle in load graph", .{ .problem = "" }, null);
    defer gpa.free(cycle.headline);
    try std.testing.expectEqualDeep(MessageParts{ .headline = "Cannot load a.star: it loads this file too, directly or through another file" }, cycle);
}
