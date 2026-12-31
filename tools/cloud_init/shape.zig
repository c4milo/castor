//! What a value in a cloud-config file can be: a part of the JSON schema in a form that maps to a Zig type.
const std = @import("std");
const Form = @import("constraint").Form;

pub const Shape = struct {
    /// Any value. The schema says nothing about it.
    is_any: bool = false,
    is_boolean: bool = false,
    is_integer: bool = false,
    /// An integer or a float.
    is_number: bool = false,
    is_text: bool = false,
    is_null: bool = false,
    /// The texts of an enum.
    choices: std.ArrayList([]const u8) = .empty,
    choice_name: []const u8 = "",
    /// The elements of a list.
    element: ?*Shape = null,
    /// The values of a dict.
    entry: ?*Shape = null,
    records: std.ArrayList(*const Record) = .empty,
    constraint: Constraint = .{},

    /// How many of the variants of a union the value needs.
    pub fn count_variants(shape: *const Shape) usize {
        var count = shape.records.items.len;
        for ([_]bool{
            shape.is_boolean,
            shape.is_integer or shape.is_number,
            shape.is_text,
            shape.choices.items.len > 0,
            shape.element != null,
            shape.entry != null,
        }) |is_there| count += @intFromBool(is_there);
        return count;
    }
};

/// What the schema says beyond the type. Each part applies only to the values of its type, as in the schema.
pub const Constraint = struct {
    elements_min: usize = 0,
    elements_max: ?usize = null,
    is_unique: bool = false,
    entries_min: usize = 0,
    number_min: ?i64 = null,
    form: ?Form = null,
    /// A text can be one of these, besides those that have the form.
    texts: []const []const u8 = &.{},
    key_form: ?Form = null,
    /// The entries that the schema of a dict knows.
    settings: []const Setting = &.{},
    /// The dict needs one of these entries or more.
    any_of: []const []const u8 = &.{},
};

pub const Setting = struct {
    key: []const u8,
    shape: *const Shape,
    is_required: bool,
    refusal: ?[]const u8,
};

/// An object with a fixed set of keys. It becomes a Zig struct.
pub const Record = struct {
    name: []const u8,
    fields: []const Field = &.{},
    fields_min: usize = 0,
    /// Exactly one of these fields has a value.
    exactly_one_of: []const []const u8 = &.{},
};

pub const Field = struct {
    /// The key in the file of cloud-init.
    key: []const u8,
    /// The key with an underscore for each character that a name in Starlark cannot have.
    name: []const u8,
    shape: *const Shape,
    is_required: bool,
    /// Why castor refuses the field, or null when a file can use it.
    refusal: ?[]const u8,
};
