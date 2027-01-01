//! dique, Spanish for a dam, checks the values in a Zig struct against rules that the struct declares, such as the
//! longest text or the largest number of a field. The declaration `rules` has one entry for each field that needs one:
//!
//! ```zig
//! pub const rules = .{
//!     .name = Rule{ .text = .{ .characters_max = 64, .other_characters = "_-" } },
//!     .port = Rule{ .range = .{ .min = 1, .max = 65_535 } },
//! };
//! ```
//!
//! A struct with a field called `rules` declares `field_rules` instead.
//!
//! A field with a text or an integer needs an entry, or the program does not compile. A field of a type that the checks do
//! not know, such as a float or a union, does not compile either. The caller checks what needs more than one value, and the
//! keys and the texts of a dict. When the values of a dict are structs or lists of structs, `check` checks each struct. They
//! can be lists of texts or other dicts too, and `check` counts their elements. A field can also hold one struct, whose type
//! has rules of its own.
//!
//! Each check takes a `scope`, a struct of the caller that says where in the input the value is:
//!
//! - `Error` is the error that a check gives.
//! - `list_elements_max` is the most elements that a list or a dict can have.
//! - `refuse(name, format, arguments)` gives the error for the field `name`, or for the element itself when `name` is null.
//! - `check_every_text(name, text, description)` refuses a text that no field can have, such as a private key. `check` calls
//!   it before the rule of the field, because the message of a rule can show the text. It also gets the keys and the texts
//!   of a dict. `description` is that of a `Format`, or null. It does not get the texts of a
//!   field with the rule `file_text`, and those in a union.
//! - `at(.{ .list, .key, .index })` gives the scope of one element of a list or a dict, or without an index that of the one
//!   struct in a field. `element` is null outside of both.
//!
//! A dict is a struct with a list `entries`, whose elements have a `key` and a `value`. A type with the declaration
//! `is_handle` is a reference to another value, and the checks do not look inside it.
const std = @import("std");

pub const text = @import("text.zig");

/// The smallest and the largest number that a rule allows.
pub const Range = struct { min: u32, max: u32 };

pub const Rule = union(enum) {
    /// The caller checks the value with code of its own.
    custom,
    /// The text, or each text in a dict, can be a whole file, such as a certificate. The caller checks it, and no message may
    /// show it.
    file_text,
    /// Every value of the type is valid.
    any,
    text: Text,
    format: Format,
    /// The most bytes of a text.
    bytes_max: usize,
    range: Range,
    /// The list of structs, enum values or handles cannot be empty. The text says why.
    non_empty: []const u8,
};

/// A text in UTF-8 that is not empty and has no control character.
pub const Text = struct {
    characters_min: usize = 1,
    characters_max: usize,
    /// What the text can have besides ASCII letters and digits. Null means every character.
    other_characters: ?[]const u8 = null,
};

pub const Format = struct {
    is_valid: *const fn ([]const u8) bool,
    /// What a valid text is, for a message: `"x" is not a date such as 2026-12-29`.
    description: []const u8,
};

/// Checks every field of the struct `value`, also inside its lists.
pub fn check(scope: anytype, value: anytype) @TypeOf(scope).Error!void {
    const Type = @TypeOf(value);
    comptime assert_fields_exist(Type);
    inline for (@typeInfo(Type).@"struct".fields) |field| {
        try check_field(scope, field.name, comptime rule_of(Type, field), @field(value, field.name));
    }
}

/// Null when the field needs no rule: its type allows only valid values, or it has structs, whose types have rules of their
/// own.
fn rule_of(comptime Type: type, comptime field: std.builtin.Type.StructField) ?Rule {
    const rules = RulesOf(Type).rules;
    if (@hasField(@TypeOf(rules), field.name)) return @field(rules, field.name);
    if (needs_rule(field.type)) @compileError(@typeName(Type) ++ " has no rule for its field " ++ field.name);
    return null;
}

/// Has the declaration `rules` of a type, or its `field_rules`.
fn RulesOf(comptime Type: type) type {
    return struct {
        const rules = if (@hasDecl(Type, "field_rules")) Type.field_rules else if (@hasDecl(Type, "rules")) Type.rules else .{};
    };
}

fn assert_fields_exist(comptime Type: type) void {
    for (@typeInfo(@TypeOf(RulesOf(Type).rules)).@"struct".fields) |rule| {
        if (!@hasField(Type, rule.name)) @compileError(@typeName(Type) ++ " has a rule for " ++ rule.name ++ ", which is no field");
    }
}

fn needs_rule(comptime Type: type) bool {
    if (Type == []const u8) return true;
    return switch (@typeInfo(Type)) {
        .int, .@"union" => true,
        .optional => |optional| needs_rule(optional.child),
        .pointer => |pointer| needs_rule(pointer.child),
        else => false,
    };
}

fn check_field(scope: anytype, name: []const u8, comptime rule: ?Rule, value: anytype) @TypeOf(scope).Error!void {
    const Type = @TypeOf(value);
    if (Type == []const u8) return check_text_rule(scope, name, rule.?, value);
    switch (@typeInfo(Type)) {
        .optional => if (value) |present| try check_field(scope, name, rule, present),
        .int => switch (rule.?) {
            .range => |range| try check_range(scope, name, value, range),
            .custom, .any => {},
            else => @compileError("the rule is for a text or a list, and the field is a number"),
        },
        .pointer => try check_list(scope, name, null, rule, value),
        else => {
            const is_file_text = comptime is_dict(Type) and rule != null and rule.? == .file_text;
            if (rule != null and rule.? != .custom and !is_file_text) @compileError("the rule is for a text, a number or a list, and the field is a " ++ @typeName(Type));
            if (comptime is_dict(Type)) return check_dict(scope, name, is_file_text, value);
            if (comptime has_only_valid_values(Type)) return;
            try check(scope.at(.{ .list = name }), value);
        },
    }
}

fn is_dict(comptime Type: type) bool {
    return @typeInfo(Type) == .@"struct" and @hasField(Type, "entries");
}

/// Checks the structs, the lists and the dicts that are the values of a dict. The keys and the texts have no rule here.
fn check_dict(scope: anytype, name: []const u8, comptime has_file_texts: bool, dict: anytype) @TypeOf(scope).Error!void {
    try check_count(scope, name, dict.entries.len, @TypeOf(scope).list_elements_max);
    for (dict.entries) |entry| {
        const Item = @TypeOf(entry.value);
        // A later message can show the key.
        if (@TypeOf(entry.key) == []const u8) try scope.check_every_text(name, entry.key, null);
        if (comptime is_dict(Item)) {
            try check_dict(scope, name, has_file_texts, entry.value);
        } else if (Item == []const u8) {
            if (!has_file_texts) try scope.check_every_text(name, entry.value, null);
        } else if (Item == []const []const u8) {
            try check_dict_list(scope, name, has_file_texts, entry.value);
        } else if (@typeInfo(Item) == .@"struct") {
            try check(scope.at(.{ .list = name, .key = entry.key }), entry.value);
        } else if (@typeInfo(Item) == .pointer) try check_list(scope, name, entry.key, null, entry.value);
    }
}

/// Checks a list of texts that is the value of a dict.
fn check_dict_list(scope: anytype, name: []const u8, comptime are_file_texts: bool, texts: []const []const u8) @TypeOf(scope).Error!void {
    try check_count(scope, name, texts.len, @TypeOf(scope).list_elements_max);
    if (are_file_texts) return;
    for (texts) |value| try scope.check_every_text(name, value, null);
}

fn check_list(scope: anytype, name: []const u8, key: ?[]const u8, comptime rule: ?Rule, list: anytype) @TypeOf(scope).Error!void {
    try check_count(scope, name, list.len, @TypeOf(scope).list_elements_max);
    if (rule != null and rule.? == .non_empty) {
        return if (list.len == 0) scope.refuse(name, rule.?.non_empty, .{}) else check_elements(scope, name, key, list);
    }
    if (@TypeOf(list) != []const []const u8) {
        if (rule != null and rule.? != .custom and rule.? != .any) @compileError("the rule is for a text or a number, and the field is a list of structs");
        return check_elements(scope, name, key, list);
    }
    for (list, 0..) |element, index| {
        // Inside a struct, a message names the list and not the position, because it already has the text.
        if (scope.element != null) try check_text_rule(scope, name, rule.?, element) else try check_text_rule(scope.at(.{ .list = name, .index = index }), null, rule.?, element);
    }
}

/// Checks the structs of a list. Handles and enum values need no check. The caller checks integers, because the only rules
/// for a list of them are `custom` and `any`.
fn check_elements(scope: anytype, name: []const u8, key: ?[]const u8, list: anytype) @TypeOf(scope).Error!void {
    if (comptime has_only_valid_values(@TypeOf(list[0]))) return;
    for (list, 0..) |element, index| try check(scope.at(.{ .list = name, .key = key, .index = index }), element);
}

pub fn check_count(scope: anytype, name: []const u8, count: usize, count_max: usize) @TypeOf(scope).Error!void {
    if (count > count_max) return scope.refuse(name, "{d} elements are more than {d}", .{ count, count_max });
}

/// Whether nothing is left to check here. False means a struct with fields to check. The resource checks a union, whose rule
/// is `custom`.
fn has_only_valid_values(comptime Type: type) bool {
    return switch (@typeInfo(Type)) {
        .@"enum", .bool, .int, .@"union" => true,
        .@"struct" => @hasDecl(Type, "is_handle"),
        else => @compileError("there is no check for a " ++ @typeName(Type) ++ " here"),
    };
}

fn check_text_rule(scope: anytype, name: ?[]const u8, comptime rule: Rule, value: []const u8) @TypeOf(scope).Error!void {
    if (rule != .file_text) try scope.check_every_text(name, value, if (rule == .format) rule.format.description else null);
    switch (rule) {
        .text => |wanted| {
            if (wanted.other_characters) |others| try check_name(scope, name, value, wanted.characters_max, others) else try check_text(scope, name, value, wanted.characters_max);
            // The checks above refused each text whose characters cannot be counted.
            if (text.count_characters(value).? < wanted.characters_min) return scope.refuse(name, "the text needs {d} characters or more", .{wanted.characters_min});
        },
        .format => |format| if (!format.is_valid(value)) return scope.refuse(name, "\"{s}\" is not " ++ format.description, .{value}),
        .bytes_max => |bytes_max| if (value.len > bytes_max) return scope.refuse(name, "{d} bytes are more than {d}", .{ value.len, bytes_max }),
        .custom, .file_text, .any => {},
        .range, .non_empty => @compileError("the rule is for a number or a list, and the field is a text"),
    }
}

/// Refuses a text that is empty, too long, not UTF-8, or that has a control character.
pub fn check_text(scope: anytype, name: ?[]const u8, value: []const u8, characters_max: usize) @TypeOf(scope).Error!void {
    if (value.len == 0) return scope.refuse(name, "the text is empty", .{});
    const characters = text.count_characters(value) orelse return scope.refuse(name, "the text has a control character, or is not UTF-8", .{});
    if (characters > characters_max) return scope.refuse(name, "the text has {d} characters, and the limit is {d}", .{ characters, characters_max });
}

/// Refuses a text that `check_text` refuses, or with a character that is not a letter, a digit, or in `others`.
pub fn check_name(scope: anytype, name: ?[]const u8, value: []const u8, characters_max: usize, others: []const u8) @TypeOf(scope).Error!void {
    try check_text(scope, name, value, characters_max);
    if (text.has_only(value, std.ascii.isAlphanumeric, others)) return;
    return scope.refuse(name, "\"{s}\" can have only ASCII letters, digits and these characters: {s}", .{ value, others });
}

pub fn check_range(scope: anytype, name: []const u8, number: u32, range: Range) @TypeOf(scope).Error!void {
    if (number < range.min or number > range.max) return scope.refuse(name, "{d} is not between {d} and {d}", .{ number, range.min, range.max });
}

/// A scope that keeps the first message.
const TestScope = struct {
    message: *std.Io.Writer,
    element: ?Element = null,

    pub const Error = error{Refused};
    pub const list_elements_max = 2;
    const Element = struct { list: []const u8, key: ?[]const u8 = null, index: ?usize = null };

    pub fn at(scope: TestScope, element: Element) TestScope {
        return .{ .message = scope.message, .element = element };
    }

    pub fn check_every_text(scope: TestScope, name: ?[]const u8, value: []const u8, comptime description: ?[]const u8) Error!void {
        if (std.mem.find(u8, value, "secret") != null) return scope.refuse(name, "a secret, and not " ++ (description orelse "a text"), .{});
    }

    pub fn refuse(scope: TestScope, name: ?[]const u8, comptime format: []const u8, arguments: anytype) Error {
        if (scope.element) |element| scope.message.print("{s}[{s}{?d}] ", .{ element.list, element.key orelse "", element.index }) catch unreachable;
        scope.message.print("{s}: " ++ format, .{name orelse "element"} ++ arguments) catch unreachable;
        return error.Refused;
    }
};

test {
    _ = text;
}

test "a struct of any program can have rules" {
    const Disk = struct {
        size: u32,
        rules: bool = false,
        pub const field_rules = .{ .size = Rule{ .range = .{ .min = 1, .max = 9 } } };
    };
    const Label = struct { key: []const u8 = "a", value: []const []const u8 = &.{"b"} };
    const Labels = struct { entries: []const struct { key: []const u8, value: struct { entries: []const Label } } };
    const Machine = struct {
        name: []const u8 = "web",
        label: []const u8 = "main",
        zones: []const []const u8 = &.{"a"},
        disks: []const Disk = &.{},
        root_disk: ?Disk = null,
        mounts: struct { entries: []const struct { key: []const u8, value: Disk } } = .{ .entries = &.{} },
        modes: []const enum { fast, safe } = &.{.fast},
        ports: []const u16 = &.{},
        labels: Labels = .{ .entries = &.{} },
        pub const rules = .{
            .name = Rule{ .text = .{ .characters_min = 2, .characters_max = 3, .other_characters = "-" } },
            .label = Rule{ .text = .{ .characters_min = 2, .characters_max = 9 } },
            .zones = Rule{ .text = .{ .characters_max = 1 } },
            .modes = Rule{ .non_empty = "the machine needs a mode" },
            .ports = Rule.custom,
        };
    };
    for ([_]struct { Machine, []const u8 }{
        .{ .{}, "" },
        .{ .{ .name = "a" }, "name: the text needs 2 characters or more" },
        .{ .{ .name = "webs" }, "name: the text has 4 characters, and the limit is 3" },
        .{ .{ .name = "a_b" }, "name: \"a_b\" can have only ASCII letters, digits and these characters: -" },
        .{ .{ .label = "\u{e9}" }, "label: the text needs 2 characters or more" },
        .{ .{ .zones = &.{ "a", "" } }, "zones[1] element: the text is empty" },
        .{ .{ .zones = &.{ "a", "b", "c" } }, "zones: 3 elements are more than 2" },
        .{ .{ .disks = &.{ .{ .size = 1 }, .{ .size = 10 } } }, "disks[1] size: 10 is not between 1 and 9" },
        .{ .{ .disks = &.{.{ .size = 0 }} }, "disks[0] size: 0 is not between 1 and 9" },
        .{ .{ .root_disk = .{ .size = 9 } }, "" },
        .{ .{ .root_disk = .{ .size = 10 } }, "root_disk[null] size: 10 is not between 1 and 9" },
        .{ .{ .mounts = .{ .entries = &.{.{ .key = "a", .value = .{ .size = 0 } }} } }, "mounts[anull] size: 0 is not between 1 and 9" },
        .{ .{ .ports = &.{ 0, 65535 } }, "" },
        .{ .{ .ports = &.{ 1, 2, 3 } }, "ports: 3 elements are more than 2" },
        .{ .{ .modes = &.{} }, "modes: the machine needs a mode" },
        .{ .{ .labels = .{ .entries = &.{.{ .key = "a", .value = .{ .entries = &.{ .{}, .{} } } }} } }, "" },
        .{ .{ .labels = .{ .entries = &.{.{ .key = "a", .value = .{ .entries = &.{ .{}, .{}, .{} } } }} } }, "labels: 3 elements are more than 2" },
        .{ .{ .labels = .{ .entries = &.{.{ .key = "a", .value = .{ .entries = &.{.{ .value = &.{ "b", "c", "d" } }} } }} } }, "labels: 3 elements are more than 2" },
    }) |case| {
        const machine, const message = case;
        var buffer: [128]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        const scope: TestScope = .{ .message = &writer };
        if (message.len == 0) try check(scope, machine) else try std.testing.expectError(error.Refused, check(scope, machine));
        try std.testing.expectEqualStrings(message, writer.buffered());
    }
}

test "the scope sees each text before a message can show it" {
    const Letter = struct {
        fn is_valid(value: []const u8) bool {
            return value.len == 1;
        }
    };
    const letter: Rule = .{ .format = .{ .is_valid = Letter.is_valid, .description = "a letter" } };
    const Texts = struct { entries: []const struct { key: []const u8, value: []const u8 } };
    const Lists = struct { entries: []const struct { key: []const u8, value: []const []const u8 } };
    const Machine = struct {
        letter: []const u8 = "a",
        name: []const u8 = "a",
        zones: []const []const u8 = &.{},
        address: ?[]const u8 = null,
        certificate: []const u8 = "a",
        labels: Texts = .{ .entries = &.{} },
        files: Texts = .{ .entries = &.{} },
        lists: Lists = .{ .entries = &.{} },
        pub const rules = .{
            .letter = letter,
            .name = Rule{ .text = .{ .characters_max = 3, .other_characters = "" } },
            .zones = letter,
            .address = Rule.custom,
            .certificate = Rule.file_text,
            .files = Rule.file_text,
        };
    };
    for ([_]struct { Machine, []const u8 }{
        .{ .{ .letter = "secret" }, "letter: a secret, and not a letter" },
        .{ .{ .name = "secret" }, "name: a secret, and not a text" },
        .{ .{ .zones = &.{ "a", "secret" } }, "zones[1] element: a secret, and not a letter" },
        .{ .{ .address = "secret" }, "address: a secret, and not a text" },
        .{ .{ .certificate = "secret" }, "" },
        .{ .{ .labels = .{ .entries = &.{.{ .key = "secret", .value = "a" }} } }, "labels: a secret, and not a text" },
        .{ .{ .labels = .{ .entries = &.{.{ .key = "a", .value = "secret" }} } }, "labels: a secret, and not a text" },
        .{ .{ .files = .{ .entries = &.{.{ .key = "a", .value = "secret" }} } }, "" },
        .{ .{ .files = .{ .entries = &.{.{ .key = "secret", .value = "a" }} } }, "files: a secret, and not a text" },
        .{ .{ .lists = .{ .entries = &.{.{ .key = "a", .value = &.{"secret"} }} } }, "lists: a secret, and not a text" },
    }) |case| {
        const machine, const message = case;
        var buffer: [128]u8 = undefined;
        var writer: std.Io.Writer = .fixed(&buffer);
        const scope: TestScope = .{ .message = &writer };
        if (message.len == 0) try check(scope, machine) else try std.testing.expectError(error.Refused, check(scope, machine));
        try std.testing.expectEqualStrings(message, writer.buffered());
    }
}
