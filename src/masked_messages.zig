//! Says in castor's words what alondra says about a value of the type `Masked`, which only `mask` makes. It also hides a
//! message that can have a part of a masked text.
const std = @import("std");
const cloud_init = @import("builtin/cloud_init/types.zig");
const MessageParts = @import("message_parts.zig").MessageParts;

const type_name = "Masked";

/// What castor prints in place of a message that can have a part of a masked text.
pub const hidden_message = "a mistake in the text of mask, and castor does not print its message";

/// Whether the message of a mistake inside a call of `mask` can have a part of the text, as `undefined: token` does.
/// castor knows only which messages have none, and the text itself can have the words of one of them.
pub fn can_have_text(message: []const u8) bool {
    // The file chose the text of `fail` itself. The others have only types, signs of the syntax and a limit.
    for ([_][]const u8{ "fail: ", "mask: the files mask more than ", "unknown binary op: ", "cannot format a value of type ", "got ", "an element: got ", "a value: got ", "unexpected newline in string", "unexpected end of file in string" }) |start| {
        if (std.mem.startsWith(u8, message, start)) return false;
    }
    return !is_type_mistake(message) and !is_argument_count(message);
}

/// Whether the message has the form `len: missing argument for x` or `mask: got 2 arguments, want at most 1`.
fn is_argument_count(message: []const u8) bool {
    const function, const problem = std.mem.cut(u8, message, ": ") orelse return false;
    if (!is_function_name(function)) return false;
    if (std.mem.cutPrefix(u8, problem, "missing argument for ")) |parameter| return is_word(parameter);
    const count = std.mem.cutPrefix(u8, problem, "got ") orelse return false;
    return count.len > 0 and std.ascii.isDigit(count[0]);
}

/// Whether the message has the form `len: for parameter 1: got int, want str`.
fn is_type_mistake(message: []const u8) bool {
    const function, const rest = std.mem.cut(u8, message, ": for parameter ") orelse return false;
    const parameter, const note = std.mem.cut(u8, rest, ": ") orelse return false;
    return is_function_name(function) and is_word(parameter) and std.mem.startsWith(u8, note, "got ");
}

/// Whether the text is the name of a function, which can have modules before it, such as `aws.data.vpc`.
fn is_function_name(text: []const u8) bool {
    var words = std.mem.splitScalar(u8, text, '.');
    while (words.next()) |word| {
        if (!is_word(word)) return false;
    }
    return true;
}

fn is_word(text: []const u8) bool {
    for (text) |byte| {
        if (!std.ascii.isAlphanumeric(byte) and byte != '_') return false;
    }
    return text.len > 0;
}

/// The parts of a message about a masked value, or null for another message. `parts` are those that castor found before.
pub fn explain(parts: MessageParts, message: []const u8) ?MessageParts {
    var explained = parts;
    if (std.mem.eql(u8, message, hidden_message)) {
        explained.headline = "The text in mask() has a mistake";
        explained.help = "The message can have a part of the text, so castor does not print it. Put quotes around the text, and check the names of variables, functions and arguments. mask() takes one argument, text";
    } else if (is_part_of_text(message)) {
        explained.headline = "A masked value cannot be a part of another text";
        explained.help = "Make the whole text first, and then mask it, as in mask(\"TOKEN=\" + token)";
    } else if (is_read(message)) {
        explained.headline = "A file cannot read a masked value";
        explained.help = "Use the text before you mask it";
    } else {
        if (!is_wrong_type(parts.note orelse return null)) return null;
        explained.help = help_for_wrong_type(parts, message);
    }
    return explained;
}

/// Whether the file joins a masked value with a text, by an operator, `format` or `join`.
fn is_part_of_text(message: []const u8) bool {
    if (std.mem.eql(u8, message, "cannot format a value of type " ++ type_name)) return true;
    if (std.mem.eql(u8, message, "join: in list, want string, got " ++ type_name)) return true;
    const operation = std.mem.cutPrefix(u8, message, "unknown binary op: ") orelse return false;
    for ([_][]const u8{ " + ", " % " }) |operator| {
        const left, const right = std.mem.cut(u8, operation, operator) orelse continue;
        if (std.mem.eql(u8, left, type_name) or std.mem.eql(u8, right, type_name)) return true;
    }
    return false;
}

/// Whether the file uses a masked value as a text or a list, such as `x[0]`, `x < y` or `x.strip()`.
fn is_read(message: []const u8) bool {
    if (std.mem.find(u8, message, type_name) == null) return false;
    for ([_][]const u8{ type_name ++ " has no .", "unknown binary op: ", "unhandled index operation " ++ type_name }) |start| {
        if (std.mem.startsWith(u8, message, start)) return true;
    }
    return std.mem.startsWith(u8, message, type_name ++ " ") and std.mem.endsWith(u8, message, " not implemented");
}

/// Whether the note says that a masked value is in the wrong place, as in `got Masked, want str`.
fn is_wrong_type(note: []const u8) bool {
    const got, _ = std.mem.cut(u8, std.mem.cutPrefix(u8, note, "got ") orelse return false, ", want ") orelse return false;
    return std.mem.find(u8, got, type_name) != null;
}

fn help_for_wrong_type(parts: MessageParts, message: []const u8) []const u8 {
    const arguments = "Only user_data and the values of engine_env take a masked value";
    if (std.mem.startsWith(u8, message, "an element: ")) return arguments ++ ". Make the whole text first, and then mask it, as in mask(cloud_config(...))";
    const name = parts.function orelse return arguments;
    if (std.mem.eql(u8, name, "mask")) return "The text is masked already. Call mask once";
    for ([_][]const u8{ "aws.", "cidr_", "coreweave.", "iso_", "linux_", "oci_", "redfish." }) |start| {
        if (std.mem.startsWith(u8, name, start)) return arguments;
    }
    // alondra numbers the parameters of its own functions, such as `len`.
    const parameter = parts.parameter orelse return arguments;
    if (std.mem.eql(u8, name, "cloud_config") or is_cloud_init_type(name)) return arguments ++ ". For cloud_config, mask its result, as in mask(cloud_config(...))";
    if (std.ascii.isDigit(parameter[0])) return "Use the text before you mask it";
    // A record of castor, such as `Ingress`.
    if (std.ascii.isUpper(name[0])) return arguments;
    return "A function of your own that passes on a masked value needs the type str | Masked";
}

/// Whether the name is that of a record such as `cloud_init.WriteFile`, which has no module in a message.
fn is_cloud_init_type(name: []const u8) bool {
    inline for (cloud_init.module_types) |Record| {
        // The name of the type in Zig, such as `builtin.cloud_init.types.WriteFile`.
        const before = std.mem.cutSuffix(u8, @typeName(Record), name) orelse "";
        if (std.mem.endsWith(u8, before, ".")) return true;
    }
    return false;
}
