//! What a check knows about the mistake that it found, besides the message: which value is wrong, and how to repair it.
//! castor shows these parts apart from each other.
const std = @import("std");
const limits = @import("limits.zig");
const Step = @import("value_finder.zig").Step;

/// A text with a limit. A text that does not fit is cut.
const Text = struct {
    storage: [limits.mistake_text_bytes]u8 = undefined,
    len: usize = 0,

    pub fn print(text: *Text, comptime format: []const u8, arguments: anytype) void {
        var writer: std.Io.Writer = .fixed(&text.storage);
        writer.print(format, arguments) catch {};
        text.len = writer.end;
    }

    /// Null when nobody wrote it.
    pub fn get(text: *const Text) ?[]const u8 {
        return if (text.len > 0) text.storage[0..text.len] else null;
    }
};

pub const Mistake = struct {
    /// The function that the file called. Empty when no check of castor found a mistake.
    function: []const u8 = "",
    steps_storage: [limits.mistake_steps_max]Step = undefined,
    steps_len: usize = 0,
    /// The text that is wrong, when the message names it and it is a part of the value at the end of the steps.
    value: ?[]const u8 = null,
    /// Where the path of the parameter starts in the message, and its length. Zero for the whole call.
    path_start: usize = 0,
    path_len: usize = 0,
    /// Where the message says what is wrong.
    reason_start: usize = 0,
    /// The length of the first sentence of the reason, when the check wrote a second one. That one says what to do.
    sentence_len: ?usize = null,
    start: Start = .value,
    /// A headline in place of the reason, for a check that has a better one.
    headline: Text = .{},
    /// What is wrong with the value, for the place beside it.
    note: Text = .{},
    help: Text = .{},

    /// What the reason starts with.
    pub const Start = enum {
        /// A value of the file, or a name.
        value,
        /// A word of castor.
        word,
        /// `it` or `they`, which stands for the parameter.
        pronoun,
        /// The number that the parameter has.
        number,

        fn of(format: []const u8) Start {
            if (std.mem.startsWith(u8, format, "it ") or std.mem.startsWith(u8, format, "they ")) return .pronoun;
            for ([_][]const u8{ "{d} is ", "{d} needs ", "0 is " }) |start| {
                if (std.mem.startsWith(u8, format, start)) return .number;
            }
            // The names of arguments and types, such as `from_port` and `gp3`, keep their case, and so does castor's.
            const first = format[0 .. std.mem.findScalar(u8, format, ' ') orelse format.len];
            if (std.mem.eql(u8, first, "castor") or std.mem.startsWith(u8, format[first.len..], " = ")) return .value;
            for (first) |byte| {
                if (!std.ascii.isLower(byte)) return .value;
            }
            return .word;
        }
    };

    /// The way from the call to the wrong value.
    pub fn steps(mistake: *const Mistake) []const Step {
        return mistake.steps_storage[0..mistake.steps_len];
    }

    /// Drops the steps that have no room. The others lead to a larger part of the call, which has the wrong value in it.
    pub fn add_step(mistake: *Mistake, step: Step) void {
        if (mistake.steps_len == mistake.steps_storage.len) return;
        mistake.steps_storage[mistake.steps_len] = step;
        mistake.steps_len += 1;
    }

    /// Keeps what a message about `function` says. The message is `function: for parameter path: reason`, or
    /// `function: reason` for an empty path.
    pub fn keep_reason(mistake: *Mistake, function: []const u8, path_len: usize, comptime format: []const u8, arguments: anytype) void {
        mistake.keep_place(function, path_len);
        mistake.start = comptime .of(format);
        // The end comes from the format, because a value of the file can have the same characters in it.
        if (comptime find_sentence_end(format)) |end| mistake.sentence_len = count_start(format[0..end], arguments);
        // A message starts with a value in quotes when that value is what is wrong.
        if (comptime std.mem.startsWith(u8, format, "\"{s}\"")) mistake.value = mistake.value orelse arguments[0];
    }

    /// Keeps a reason as `keep_reason` does. The text has no value of the file.
    pub fn keep_text(mistake: *Mistake, function: []const u8, path_len: usize, text: []const u8) void {
        mistake.keep_place(function, path_len);
        mistake.start = .of(text);
        mistake.sentence_len = find_sentence_end(text);
    }

    fn keep_place(mistake: *Mistake, function: []const u8, path_len: usize) void {
        mistake.function = function;
        mistake.path_len = path_len;
        mistake.path_start = function.len + ": for parameter ".len;
        mistake.reason_start = if (path_len > 0) mistake.path_start + path_len + ": ".len else function.len + ": ".len;
    }
};

/// Where the first sentence ends, when another one is after it. A text in quotes is an example.
pub fn find_sentence_end(text: []const u8) ?usize {
    var in_quotes = false;
    for (text, 0..) |byte, index| {
        if (byte == '"') in_quotes = !in_quotes;
        if (in_quotes or index + 2 >= text.len) continue;
        if (std.mem.startsWith(u8, text[index..], ". ") and std.ascii.isUpper(text[index + 2])) return index;
    }
    return null;
}

/// The length of the start of a format, with the first of the arguments.
fn count_start(comptime format: []const u8, arguments: anytype) usize {
    const fields = @typeInfo(@TypeOf(arguments)).@"struct".fields;
    const count = comptime std.mem.countScalar(u8, format, '{');
    comptime var types: [count]type = undefined;
    inline for (&types, fields[0..count]) |*Type, field| Type.* = field.type;
    var first: @Tuple(&types) = undefined;
    inline for (0..count) |index| first[index] = arguments[index];
    return @intCast(std.fmt.count(format, first));
}
