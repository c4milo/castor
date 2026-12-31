//! Reads the JSON schema of cloud-init: which values each key takes, without the deprecated ones.
const std = @import("std");
const overrides_module = @import("overrides.zig");
const shape_module = @import("shape.zig");
const Form = @import("constraint").Form;

const Allocator = std.mem.Allocator;
const Constraint = shape_module.Constraint;
const Field = shape_module.Field;
const Lookup = overrides_module.Lookup;
const Object = std.json.ObjectMap;
const Record = shape_module.Record;
const Setting = shape_module.Setting;
const Shape = shape_module.Shape;
const Value = std.json.Value;

pub const Error = Allocator.Error || error{UnsupportedSchema};

pub const Schema = struct {
    arena: Allocator,
    definitions: Object,
    lookup: Lookup,
    /// The objects with a fixed set of keys, under their paths, in the order of their first use.
    records: std.StringArrayHashMapUnmanaged(*Record) = .empty,

    /// A part of the schema, and where it is.
    const Node = struct { path: []const u8, object: Object };

    /// The record of all the top-level keys.
    pub fn read(schema: *Schema, root: Object) Error!*const Record {
        var properties: Object = .empty;
        for (root.get("allOf").?.array.items) |part| {
            const module = try schema.follow(.{ .path = "", .object = part.object });
            // Several modules use the key `fqdn`, with the same type.
            for (module.object.get("properties").?.object.keys(), module.object.get("properties").?.object.values()) |key, value| {
                const known = try properties.getOrPut(schema.arena, key);
                if (!known.found_existing) known.value_ptr.* = value;
            }
        }
        // The keys in the order of the alphabet, as in the list of the schema.
        const Order = struct {
            keys: []const []const u8,

            pub fn lessThan(order: @This(), left: usize, right: usize) bool {
                return std.mem.lessThan(u8, order.keys[left], order.keys[right]);
            }
        };
        properties.sort(Order{ .keys = properties.keys() });
        var object: Object = .empty;
        try object.put(schema.arena, "properties", .{ .object = properties });
        const record = try schema.read_record(.{ .path = "", .object = object });
        try schema.lookup.assert_all_used();
        return record;
    }

    /// Replaces a reference with its definition. The keys beside the reference stay.
    fn follow(schema: *Schema, node: Node) Error!Node {
        const reference = node.object.get("$ref") orelse return node;
        const name = reference.string["#/$defs/".len..];
        var object = try schema.definitions.get(name).?.object.clone(schema.arena);
        for (node.object.keys(), node.object.values()) |key, value| {
            if (!std.mem.eql(u8, key, "$ref")) try object.put(schema.arena, key, value);
        }
        return schema.follow(.{ .path = try schema.join("#", name), .object = object });
    }

    fn join(schema: *Schema, left: []const u8, right: []const u8) Error![]const u8 {
        return std.mem.concat(schema.arena, u8, &.{ left, right });
    }

    fn refuse(node: Node, message: []const u8) error{UnsupportedSchema} {
        std.debug.print("{s}: {s}\n", .{ if (node.path.len == 0) "the top level" else node.path, message });
        return error.UnsupportedSchema;
    }

    /// The form for a pattern or a format of the schema, or null when it allows every text.
    fn form_of(node: Node, text: []const u8) error{UnsupportedSchema}!?Form {
        const forms = [_]struct { []const u8, ?Form }{
            .{ "uri", .uri },
            .{ "hostname", .hostname },
            .{ "date", .date },
            .{ "^([0-9]+)?\\.?[0-9]+[BKMGT]$", .size },
            .{ "^[-_0-9a-zA-Z]+(,[-_0-9a-zA-Z]+)*$", .tags },
            .{ "^[0-9a-zA-Z_]+$", .word },
            .{ "^[0-9a-zA-Z -_]+$", .repository_id },
            .{ "^.+$", .not_empty },
            .{ "^.*$", null },
        };
        for (forms) |form| if (std.mem.eql(u8, form[0], text)) return form[1];
        return refuse(node, "castor has no check for a pattern or a format of the schema");
    }

    /// `name` is for a new enum.
    fn read_shape(schema: *Schema, given: Node, name: []const u8) Error!*Shape {
        const node = try schema.follow(given);
        const shape = try schema.arena.create(Shape);
        shape.* = .{};
        try schema.add(shape, node, name);
        // The schema has no type here, or an empty one.
        if (shape.count_variants() == 0) {
            if (try schema.lookup.has("texts", node.path)) shape.is_text = true else shape.is_any = true;
        }
        if (shape.is_text and shape.choices.items.len > 0) {
            if (shape.constraint.form != null) shape.constraint.texts = shape.choices.items;
            shape.choices = .empty;
        }
        return shape;
    }

    /// Adds what the node allows to the shape.
    fn add(schema: *Schema, shape: *Shape, node: Node, name: []const u8) Error!void {
        const alternatives = alternatives_of(node.object);
        if (alternatives.len > 0) {
            for (alternatives) |alternative| {
                const part = try schema.follow(.{ .path = node.path, .object = alternative.object });
                if (!is_deprecated(part.object)) try schema.add(shape, part, name);
            }
            return;
        }
        if (node.object.get("enum")) |texts| return schema.add_enum(shape, node, texts.array.items, name);
        const types = node.object.get("type") orelse {
            if (node.object.contains("properties") or node.object.contains("patternProperties")) try schema.add_object(shape, node);
            return;
        };
        switch (types) {
            .string => |text| try schema.add_type(shape, node, text, name),
            .array => |list| for (list.items) |item| try schema.add_type(shape, node, item.string, name),
            else => return refuse(node, "the type is no text"),
        }
    }

    const JsonType = enum { boolean, integer, number, string, null, array, object };

    fn add_type(schema: *Schema, shape: *Shape, node: Node, text: []const u8, name: []const u8) Error!void {
        switch (std.meta.stringToEnum(JsonType, text) orelse return refuse(node, "the type is unknown")) {
            .boolean => shape.is_boolean = true,
            .integer => shape.is_integer = true,
            .number => shape.is_number = true,
            .null => shape.is_null = true,
            .string => {
                shape.is_text = true;
                for ([_][]const u8{ "pattern", "format" }) |key| {
                    if (node.object.get(key)) |form| shape.constraint.form = try form_of(node, form.string);
                }
            },
            .array => try schema.add_list(shape, node, name),
            .object => try schema.add_object(shape, node),
        }
        if (node.object.get("minimum")) |minimum| shape.constraint.number_min = minimum.integer;
    }

    fn add_enum(schema: *Schema, shape: *Shape, node: Node, values: []const Value, name: []const u8) Error!void {
        shape.choice_name = try schema.lookup.name_of(node.path) orelse name;
        var booleans: usize = 0;
        for (values) |value| switch (value) {
            .string => |text| try shape.choices.append(schema.arena, text),
            .bool => booleans += 1,
            else => return refuse(node, "an enum has a value that is no text and no boolean"),
        };
        if (booleans == 1) return refuse(node, "an enum has only one of the two booleans");
        shape.is_boolean = shape.is_boolean or booleans > 0;
    }

    fn add_list(schema: *Schema, shape: *Shape, node: Node, name: []const u8) Error!void {
        if (node.object.get("minItems")) |minimum| shape.constraint.elements_min = @intCast(minimum.integer);
        if (node.object.get("maxItems")) |maximum| shape.constraint.elements_max = @intCast(maximum.integer);
        if (node.object.get("uniqueItems")) |unique| shape.constraint.is_unique = unique.bool;
        if (shape.element != null) return refuse(node, "the key takes two kinds of lists");
        const items: Object = if (node.object.get("items")) |items| items.object else .empty;
        shape.element = try schema.read_shape(.{ .path = try schema.join(node.path, "[]"), .object = items }, name);
    }

    fn add_object(schema: *Schema, shape: *Shape, node: Node) Error!void {
        const patterns = node.object.get("patternProperties");
        if (!try schema.is_dict(node)) return shape.records.append(schema.arena, try schema.read_named_record(node));
        if (try schema.lookup.has("no_dict", node.path)) return;
        var values: Object = .empty;
        if (patterns) |all| {
            // An object whose values are all deprecated is deprecated.
            if (is_deprecated(all.object.values()[0].object)) return;
            if (all.object.count() > 1) return refuse(node, "an object has two patterns for its keys");
            values = all.object.values()[0].object;
            shape.constraint.key_form = try form_of(node, all.object.keys()[0]);
        } else if (node.object.get("additionalProperties")) |others| if (others == .object) {
            values = others.object;
        };
        shape.entry = try schema.read_shape(.{ .path = try schema.join(node.path, "{}"), .object = values }, "");
        if (node.object.get("minProperties")) |minimum| shape.constraint.entries_min = @intCast(minimum.integer);
        shape.constraint.settings = try schema.read_settings(node);
        shape.constraint.any_of = try schema.any_of(node);
    }

    /// Whether the object takes keys that the schema does not name.
    fn is_dict(schema: *Schema, node: Node) Error!bool {
        if (try schema.lookup.has("open", node.path)) return true;
        if (!node.object.contains("properties") or node.object.contains("patternProperties")) return true;
        const others = node.object.get("additionalProperties") orelse return false;
        if (others == .bool and !others.bool) return false;
        return !try schema.lookup.has("closed", node.path);
    }

    fn read_settings(schema: *Schema, node: Node) Error![]const Setting {
        const properties = node.object.get("properties") orelse return &.{};
        var settings: std.ArrayList(Setting) = .empty;
        for (properties.object.keys(), properties.object.values()) |key, value| {
            const inner = try schema.follow(.{ .path = try schema.path_of(node.path, key), .object = value.object });
            const refusal = try schema.refusal_of(inner, properties.object, try schema.path_of(node.path, key));
            const shape = try schema.read_shape(inner, "");
            if (refusal == null and (shape.element != null or shape.entry != null or shape.records.items.len > 0)) return refuse(inner, "a setting takes a list or a dict");
            try settings.append(schema.arena, .{ .key = key, .shape = shape, .is_required = is_required(node.object, key), .refusal = refusal });
        }
        return settings.items;
    }

    /// The names in the alternatives of `anyOf`, each of which requires one key.
    fn any_of(schema: *Schema, node: Node) Error![]const []const u8 {
        const alternatives = node.object.get("anyOf") orelse return &.{};
        var names: std.ArrayList([]const u8) = .empty;
        for (alternatives.array.items) |alternative| {
            const keys = alternative.object.get("required").?.array.items;
            if (keys.len != 1) return refuse(node, "an alternative requires more than one key");
            try names.append(schema.arena, keys[0].string);
        }
        return names.items;
    }

    /// The record for an object with a name in overrides.zon.
    fn read_named_record(schema: *Schema, node: Node) Error!*const Record {
        var path = node.path;
        // The schema tells some objects apart by the one value that their key `type` can have.
        if (node.object.get("properties").?.object.get("type")) |kind| if (kind.object.get("enum")) |values| {
            if (values.array.items.len == 1) path = try schema.path_of(path, values.array.items[0].string);
        };
        if (schema.records.get(path)) |known| return known;
        return schema.read_record(.{ .path = path, .object = node.object });
    }

    fn read_record(schema: *Schema, node: Node) Error!*const Record {
        const name = try schema.lookup.name_of(node.path) orelse return refuse(node, "the object has no name in overrides.zon");
        const record = try schema.arena.create(Record);
        record.* = .{ .name = name };
        // Before the fields, so that a record comes before those that it uses.
        try schema.records.put(schema.arena, node.path, record);
        const properties = node.object.get("properties").?.object;
        var fields: std.ArrayList(Field) = .empty;
        for (properties.keys(), properties.values()) |key, value| {
            if (try schema.read_field(node, properties, key, value.object, if (node.path.len == 0) "" else name)) |field| try fields.append(schema.arena, field);
        }
        record.fields = fields.items;
        if (node.object.get("minProperties")) |minimum| record.fields_min = @intCast(minimum.integer);
        try schema.add_choices(record, fields.items, node);
        return record;
    }

    fn read_field(schema: *Schema, outer: Node, properties: Object, key: []const u8, object: Object, record_name: []const u8) Error!?Field {
        const path = try schema.path_of(outer.path, key);
        // The deprecation can be in a part of `allOf`, beside the definition.
        const node = try schema.follow(.{ .path = path, .object = try schema.merge_all_of(object) });
        const refusal = try schema.refusal_of(node, properties, path);
        const name = try schema.arena.dupe(u8, key);
        std.mem.replaceScalar(u8, name, '-', '_');
        std.mem.replaceScalar(u8, name, '/', '_');
        const is_name = std.mem.eql(u8, name, key);
        // A file cannot write the old name of a key, such as `ca-certs`.
        if (refusal != null and !is_name) return null;
        if (!is_name and properties.contains(name)) return refuse(node, "two keys give the same name");
        var shape: *Shape = undefined;
        if (refusal == null) {
            shape = try schema.read_shape(node, try schema.enum_name(record_name, name));
        } else {
            shape = try schema.arena.create(Shape);
            shape.* = .{ .is_any = true };
        }
        const is_needed = is_required(outer.object, key) or try schema.lookup.has("required", path);
        return .{ .key = key, .name = name, .shape = shape, .is_required = is_needed and refusal == null, .refusal = refusal };
    }

    fn merge_all_of(schema: *Schema, object: Object) Error!Object {
        const parts = object.get("allOf") orelse return object;
        var merged: Object = .empty;
        for (parts.array.items) |part| {
            for (part.object.keys(), part.object.values()) |key, value| try merged.put(schema.arena, key, value);
        }
        return merged;
    }

    /// Marks the fields that the alternatives of `oneOf` require.
    fn add_choices(schema: *Schema, record: *Record, fields: []Field, node: Node) Error!void {
        const alternatives = node.object.get("oneOf") orelse return;
        var kept: std.ArrayList([]const Value) = .empty;
        for (alternatives.array.items) |alternative| {
            const keys = (alternative.object.get("required") orelse return).array.items;
            if (are_usable(fields, keys)) try kept.append(schema.arena, keys);
        }
        if (kept.items.len == 1) {
            for (kept.items[0]) |key| find_field(fields, key.string).?.is_required = true;
            return;
        }
        var names: std.ArrayList([]const u8) = .empty;
        for (kept.items) |keys| {
            if (keys.len != 1) return refuse(node, "an alternative requires more than one key");
            try names.append(schema.arena, keys[0].string);
        }
        record.exactly_one_of = names.items;
    }

    fn are_usable(fields: []Field, keys: []const Value) bool {
        for (keys) |key| {
            const field = find_field(fields, key.string) orelse return false;
            if (field.refusal != null) return false;
        }
        return true;
    }

    fn find_field(fields: []Field, key: []const u8) ?*Field {
        for (fields) |*field| {
            if (std.mem.eql(u8, field.key, key)) return field;
        }
        return null;
    }

    /// Why castor refuses the key, or null. `properties` has the keys beside it.
    fn refusal_of(schema: *Schema, node: Node, properties: Object, path: []const u8) Error!?[]const u8 {
        if (try schema.lookup.refusal_of(path)) |message| return message;
        if (!is_deprecated(node.object)) return null;
        const description = (node.object.get("deprecated_description") orelse return refuse(node, "the schema does not say what replaces the key")).string;
        var parts = std.mem.splitSequence(u8, description, "**");
        _ = parts.first();
        const replacement = parts.next() orelse return refuse(node, "the schema does not name what replaces the key");
        if (!properties.contains(replacement)) return refuse(node, "the schema has no key with the name that replaces the key");
        return try std.fmt.allocPrint(schema.arena, "cloud-init deprecated it in version {s}. Use {s}", .{ node.object.get("deprecated_version").?.string, replacement });
    }

    fn path_of(schema: *Schema, outer: []const u8, key: []const u8) Error![]const u8 {
        return if (outer.len == 0) key else std.mem.join(schema.arena, ".", &.{ outer, key });
    }

    /// `WriteFile` and `encoding` give `WriteFileEncoding`.
    fn enum_name(schema: *Schema, record: []const u8, field: []const u8) Error![]const u8 {
        var name: std.ArrayList(u8) = .empty;
        try name.appendSlice(schema.arena, record);
        var words = std.mem.tokenizeScalar(u8, field, '_');
        while (words.next()) |word| {
            try name.append(schema.arena, std.ascii.toUpper(word[0]));
            try name.appendSlice(schema.arena, word[1..]);
        }
        return name.items;
    }
};

/// The parts of `oneOf` or `anyOf` that say which values are allowed. Others only require keys.
fn alternatives_of(object: Object) []const Value {
    const all = object.get("oneOf") orelse object.get("anyOf") orelse return &.{};
    for (all.array.items) |alternative| {
        if (alternative.object.count() == 1 and alternative.object.contains("required")) return &.{};
    }
    return all.array.items;
}

/// `changed` marks a value that a later version of cloud-init will refuse.
fn is_deprecated(object: Object) bool {
    for ([_][]const u8{ "deprecated", "changed" }) |key| {
        if (object.get(key)) |value| if (value.bool) return true;
    }
    return false;
}

fn is_required(object: Object, key: []const u8) bool {
    const required = object.get("required") orelse return false;
    for (required.array.items) |name| {
        if (std.mem.eql(u8, name.string, key)) return true;
    }
    return false;
}
