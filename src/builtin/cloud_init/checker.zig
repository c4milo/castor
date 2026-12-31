//! Checks the arguments of `cloud_config` against the schema of cloud-init. A failure has the path of the wrong value, such
//! as `write_files[0].path`.
const std = @import("std");
const alondra = @import("alondra");
const constraint_module = @import("constraint.zig");
const content = @import("content.zig");
const forms = @import("forms.zig");
const json = @import("json.zig");
const limits = @import("../../limits.zig");
const Mistake = @import("../../mistake.zig").Mistake;

const Constraint = constraint_module.Constraint;
const Error = alondra.Error;
const Value = alondra.Value;

/// Where a value is, from the outside in.
pub const Path = struct {
    parent: ?*const Path = null,
    step: Step = .start,

    const Step = union(enum) {
        start,
        /// A field of a record.
        name: []const u8,
        /// A key of a dict.
        key: []const u8,
        index: usize,
    };

    pub fn at_name(path: *const Path, name: []const u8) Path {
        return .{ .parent = path, .step = .{ .name = name } };
    }

    pub fn at_key(path: *const Path, key: []const u8) Path {
        return .{ .parent = path, .step = .{ .key = key } };
    }

    pub fn at_index(path: *const Path, index: usize) Path {
        return .{ .parent = path, .step = .{ .index = index } };
    }

    pub fn format(path: Path, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const parent = path.parent orelse return;
        try writer.print("{f}", .{parent.*});
        switch (path.step) {
            .start => {},
            .name, .key => |name| try writer.print("{s}{s}", .{ if (parent.parent == null) "" else ".", name }),
            .index => |index| try writer.print("[{d}]", .{index}),
        }
    }

    fn add_steps(path: Path, mistake: *Mistake) void {
        const parent = path.parent orelse return;
        parent.add_steps(mistake);
        switch (path.step) {
            .start => {},
            .name => |name| mistake.add_step(.{ .argument = name }),
            .key => |key| mistake.add_step(.{ .key = key }),
            .index => |index| mistake.add_step(.{ .index = index }),
        }
    }
};

pub const Checker = struct {
    evaluator: *alondra.Evaluator,
    /// Keeps what the check that fails knows.
    mistake: *Mistake,

    const function = "cloud_config";

    pub fn refuse(checker: Checker, path: Path, comptime format: []const u8, arguments: anytype) Error {
        path.add_steps(checker.mistake);
        checker.mistake.keep_reason(function, std.fmt.count("{f}", .{path}), format, arguments);
        return checker.evaluator.fail(function ++ ": for parameter {f}: " ++ format, .{path} ++ arguments);
    }

    /// Fails with a text from the tables, which has no value of the file.
    fn refuse_with_text(checker: Checker, path: Path, text: []const u8) Error {
        path.add_steps(checker.mistake);
        checker.mistake.keep_text(function, std.fmt.count("{f}", .{path}), text);
        return checker.evaluator.fail(function ++ ": for parameter {f}: {s}", .{ path, text });
    }

    pub fn check_record(checker: Checker, path: *const Path, record: anytype) Error!void {
        const Record = @TypeOf(record);
        var given: usize = 0;
        inline for (@typeInfo(Record).@"struct".fields) |field| {
            const inner = path.at_name(field.name);
            const value = @field(record, field.name);
            if (comptime has(Record, "refusals", field.name)) {
                if (is_given(value)) return checker.refuse_with_text(inner, @field(Record.refusals, field.name));
                continue;
            }
            given += @intFromBool(is_given(value));
            const constraint = comptime if (has(Record, "constraints", field.name)) @field(Record.constraints, field.name) else Constraint{};
            try checker.check_value(&inner, value, &constraint);
        }
        if (@hasDecl(Record, "fields_min") and given < Record.fields_min) return checker.refuse(path.*, "give at least {d} argument", .{Record.fields_min});
        if (@hasDecl(Record, "exactly_one_of")) try checker.check_choice(path, record);
        try content.check(checker, path, record);
    }

    fn has(comptime Record: type, comptime table: []const u8, comptime field: []const u8) bool {
        return @hasDecl(Record, table) and @hasField(@TypeOf(@field(Record, table)), field);
    }

    /// None is the same as no value.
    fn is_given(value: anytype) bool {
        if (@typeInfo(@TypeOf(value)) != .optional) return true;
        const known = value orelse return false;
        return if (@TypeOf(known) == Value) known != .none else true;
    }

    fn check_choice(checker: Checker, path: *const Path, record: anytype) Error!void {
        const names = @TypeOf(record).exactly_one_of;
        var count: usize = 0;
        inline for (names) |name| count += @intFromBool(@field(record, name) != null);
        if (count == 1) return;
        const list = comptime blk: {
            var text: []const u8 = names[0];
            for (names[1..]) |name| text = text ++ " or " ++ name;
            break :blk text;
        };
        if (count == 0) return checker.refuse(path.*, "it needs {s}", .{list});
        return checker.refuse(path.*, "it can have only {s}, and not both", .{list});
    }

    pub fn check_value(checker: Checker, path: *const Path, value: anytype, constraint: *const Constraint) Error!void {
        const Host = @TypeOf(value);
        if (Host == Value) return checker.check_free_value(path, value, constraint, 1);
        switch (@typeInfo(Host)) {
            .optional => if (value) |known| try checker.check_value(path, known, constraint),
            .bool, .@"enum" => {},
            .int => try checker.check_minimum(path, value, constraint),
            .float => {
                if (!std.math.isFinite(value)) return checker.refuse(path.*, "{d} is not a finite number", .{value});
                try checker.check_minimum(path, value, constraint);
            },
            .pointer => if (@typeInfo(Host).pointer.child == u8) try checker.check_text(path, value, constraint) else try checker.check_list(path, value, constraint),
            .@"union" => switch (value) {
                inline else => |variant| try checker.check_value(path, variant, constraint),
            },
            .@"struct" => if (@hasDecl(Host, "is_dict")) try checker.check_dict(path, value, constraint) else try checker.check_record(path, value),
            else => comptime unreachable,
        }
    }

    fn check_minimum(checker: Checker, path: *const Path, number: anytype, constraint: *const Constraint) Error!void {
        const minimum = constraint.number_min orelse return;
        const is_low = if (@TypeOf(number) == f64) number < @as(f64, @floatFromInt(minimum)) else number < minimum;
        if (is_low) return checker.refuse(path.*, "{d} is less than {d}", .{ number, minimum });
    }

    fn check_text(checker: Checker, path: *const Path, text: []const u8, constraint: *const Constraint) Error!void {
        // A file can use one long text many times, so this work counts as steps of the run.
        try checker.evaluator.spend_bytes(text.len);
        if (!std.unicode.utf8ValidateSlice(text)) return checker.refuse(path.*, "the text is not UTF-8", .{});
        if (constraint.form == null and constraint.texts.len == 0) return;
        for (constraint.texts) |known| if (std.mem.eql(u8, known, text)) return;
        if (constraint.form) |form| {
            if (forms.has_form(text, form)) return;
            // The URL of a proxy can have a password.
            if (form == .uri) return checker.refuse(path.*, "the text is not {s}", .{forms.description_of(form)});
            return checker.refuse(path.*, "\"{s}\" is not {s}", .{ text, forms.description_of(form) });
        } else return checker.refuse(path.*, "\"{s}\" is not one of: {f}", .{ text, List{ .texts = constraint.texts } });
    }

    fn check_list(checker: Checker, path: *const Path, list: anytype, constraint: *const Constraint) Error!void {
        try checker.check_elements_count(path, list.len, constraint);
        for (list, 0..) |element, index| {
            try checker.check_value(&path.at_index(index), element, constraint.element orelse &.{});
            if (constraint.is_unique) try checker.check_first(path, list, index);
        }
    }

    fn check_elements_count(checker: Checker, path: *const Path, count: usize, constraint: *const Constraint) Error!void {
        if (count > limits.list_elements_max) return checker.refuse(path.*, "{d} elements are more than {d}", .{ count, limits.list_elements_max });
        const maximum = constraint.elements_max orelse {
            if (count < constraint.elements_min) return checker.refuse(path.*, "the list is empty, and it needs one element or more", .{});
            return;
        };
        if (count >= constraint.elements_min and count <= maximum) return;
        if (constraint.elements_min == maximum) return checker.refuse(path.*, "the number of elements is {d}, and it must be {d}", .{ count, maximum });
        return checker.refuse(path.*, "the number of elements is {d}, and it must be from {d} to {d}", .{ count, constraint.elements_min, maximum });
    }

    /// The schema asks for this only in lists of texts.
    fn check_first(checker: Checker, path: *const Path, list: anytype, index: usize) Error!void {
        if (@TypeOf(list) != []const []const u8) return;
        for (list[0..index]) |earlier| {
            if (std.mem.eql(u8, earlier, list[index])) return checker.refuse(path.at_index(index), "the list has \"{s}\" already", .{earlier});
        }
    }

    fn check_dict(checker: Checker, path: *const Path, dict: anytype, constraint: *const Constraint) Error!void {
        try checker.check_entries_count(path, dict.entries.len, constraint);
        for (dict.entries) |entry| {
            try checker.check_key(path, entry.key, constraint);
            const inner = path.at_key(entry.key);
            const setting = find_setting(constraint, entry.key) orelse {
                try checker.check_value(&inner, entry.value, constraint.entry orelse &.{});
                continue;
            };
            try checker.check_setting(&inner, free_kind_of(entry.value), setting);
            try checker.check_value(&inner, entry.value, &setting.constraint);
        }
        try checker.check_settings_there(path, dict, constraint);
    }

    fn check_entries_count(checker: Checker, path: *const Path, count: usize, constraint: *const Constraint) Error!void {
        if (count > limits.list_elements_max) return checker.refuse(path.*, "{d} entries are more than {d}", .{ count, limits.list_elements_max });
        if (count < constraint.entries_min) return checker.refuse(path.*, "the dict is empty", .{});
    }

    fn check_key(checker: Checker, path: *const Path, key: []const u8, constraint: *const Constraint) Error!void {
        try checker.evaluator.spend_bytes(key.len);
        if (!std.unicode.utf8ValidateSlice(key)) return checker.refuse(path.*, "a key is not UTF-8", .{});
        if (!json.is_key(key)) return checker.refuse(path.*, "a key has more than {d} characters in the file", .{limits.cloud_config_key_characters_max});
        const form = constraint.key_form orelse return;
        if (!forms.has_form(key, form)) return checker.refuse(path.*, "the key \"{s}\" is not {s}", .{ key, forms.description_of(form) });
    }

    fn check_setting(checker: Checker, path: *const Path, kind: FreeKind, setting: *const Constraint.Setting) Error!void {
        if (setting.refusal) |refusal| return checker.refuse_with_text(path.*, refusal);
        const kinds = setting.kinds;
        if (std.meta.eql(kinds, Constraint.Kinds{})) return;
        const is_taken = switch (kind) {
            .none => kinds.none,
            .bool => kinds.boolean,
            .int => kinds.integer or kinds.number,
            .float => kinds.number,
            .str => kinds.text,
            .list, .dict, .other => false,
        };
        if (!is_taken) return checker.refuse(path.*, "got {s}, and it takes {f}", .{ kind.description(), KindList{ .kinds = kinds } });
    }

    /// Checks that the dict has the settings that cloud-init needs.
    fn check_settings_there(checker: Checker, path: *const Path, dict: anytype, constraint: *const Constraint) Error!void {
        for (constraint.settings) |setting| {
            if (setting.is_required and !has_key(dict, setting.key)) return checker.refuse(path.*, "it needs the key {s}", .{setting.key});
        }
        for (constraint.any_of) |key| {
            if (has_key(dict, key)) return;
        }
        if (constraint.any_of.len > 0) return checker.refuse(path.*, "it needs one of these keys: {f}", .{List{ .texts = constraint.any_of }});
    }

    /// Checks a value of a dict or a list for which the schema has no type.
    fn check_free_value(checker: Checker, path: *const Path, value: Value, constraint: *const Constraint, depth: usize) Error!void {
        if (depth > limits.cloud_config_depth_max) return checker.refuse(path.*, "the value is more than {d} levels deep", .{limits.cloud_config_depth_max});
        switch (value.kind()) {
            .none, .boolean => {},
            .integer => if (value.to_i64()) |number| try checker.check_minimum(path, number, constraint) else return checker.refuse(path.*, "the integer needs more than 64 bits", .{}),
            .float => try checker.check_value(path, value.cast(alondra.object.Float).number, constraint),
            .string => try checker.check_text(path, value.text().?, constraint),
            .list, .tuple => {
                const elements = json.elements_of(value);
                try checker.check_elements_count(path, elements.len, constraint);
                // A list can hold the same list many times, so the limits of depth and length are not enough.
                try checker.evaluator.spend(elements.len);
                for (elements, 0..) |element, index| try checker.check_free_value(&path.at_index(index), element, &.{}, depth + 1);
            },
            .dict => try checker.check_free_dict(path, value.cast(alondra.object.Dict), depth),
            else => return checker.refuse(path.*, "the value has the type {s}, and it can be only None, a bool, an int, a float, a str, a list, a tuple or a dict", .{value.type_name()}),
        }
    }

    fn check_free_dict(checker: Checker, path: *const Path, dict: *const alondra.object.Dict, depth: usize) Error!void {
        const entries = dict.table.all();
        try checker.check_entries_count(path, entries.len, &.{});
        try checker.evaluator.spend(entries.len);
        for (entries) |entry| {
            const key = entry.key.text() orelse return checker.refuse(path.*, "a key has the type {s}, and it can be only a str", .{entry.key.type_name()});
            try checker.check_key(path, key, &.{});
            try checker.check_free_value(&path.at_key(key), entry.value, &.{}, depth + 1);
        }
    }
};

fn find_setting(constraint: *const Constraint, key: []const u8) ?*const Constraint.Setting {
    for (constraint.settings) |*setting| {
        if (std.mem.eql(u8, setting.key, key)) return setting;
    }
    return null;
}

fn has_key(dict: anytype, key: []const u8) bool {
    for (dict.entries) |entry| {
        if (std.mem.eql(u8, entry.key, key)) return true;
    }
    return false;
}

const FreeKind = enum {
    none,
    bool,
    int,
    float,
    str,
    list,
    dict,
    other,

    fn description(kind: FreeKind) []const u8 {
        return switch (kind) {
            .none => "None",
            .bool => "a bool",
            .int => "an int",
            .float => "a float",
            .str => "a str",
            .list => "a list",
            .dict => "a dict",
            .other => "a value of another type",
        };
    }
};

/// The kind of a value in a dict of settings. Such a dict holds values of any type, or a union of simple types.
fn free_kind_of(value: anytype) FreeKind {
    if (@TypeOf(value) == Value) return switch (value.kind()) {
        .none => .none,
        .boolean => .bool,
        .integer => .int,
        .float => .float,
        .string => .str,
        .list, .tuple => .list,
        .dict => .dict,
        else => .other,
    };
    return switch (@typeInfo(@TypeOf(value))) {
        .bool => .bool,
        .int => .int,
        .float => .float,
        .pointer => |pointer| if (pointer.child == u8) .str else .list,
        .@"union" => switch (value) {
            inline else => |variant| free_kind_of(variant),
        },
        else => .other,
    };
}

/// Texts with commas between them.
const List = struct {
    texts: []const []const u8,

    pub fn format(list: List, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        for (list.texts, 0..) |text, index| try writer.print("{s}{s}", .{ if (index > 0) ", " else "", text });
    }
};

/// The names of the types in Starlark, such as `a str or None`.
const KindList = struct {
    kinds: Constraint.Kinds,

    pub fn format(list: KindList, writer: *std.Io.Writer) std.Io.Writer.Error!void {
        const names = .{ .boolean = "a bool", .integer = "an int", .number = "a float", .text = "a str", .none = "None" };
        var is_first = true;
        inline for (@typeInfo(Constraint.Kinds).@"struct".fields) |field| {
            if (@field(list.kinds, field.name)) {
                try writer.print("{s}{s}", .{ if (is_first) "" else " or ", @field(names, field.name) });
                is_first = false;
            }
        }
    }
};
