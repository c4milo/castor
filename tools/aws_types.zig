//! Writes the Zig types of the requests to AWS, and of the answers, from AWS's own model of a service:
//! `zig build aws-types -- <models>`.
//! `<models>` is the folder `models` of https://github.com/aws/api-models-aws. Each model is a file of JSON in Smithy, the
//! language in which AWS defines its APIs: https://smithy.io/2.0/spec/json-ast.html
const std = @import("std");
const parameter_name = @import("parameter_name");

const Allocator = std.mem.Allocator;
const Io = std.Io;
const Object = std.json.ObjectMap;
const Value = std.json.Value;

const model_bytes_max = 64 << 20;
const operations_bytes_max = 1 << 20;

const Operations = struct {
    /// The path of the model in the folder.
    model: []const u8,
    operations: []const ShapeOptions,
    /// Changes to the structures inside the requests.
    structures: []const ShapeOptions = &.{},
    /// Changes to the structures of the answers. They have the same options, but no blob and no union.
    outputs: []const ShapeOptions = &.{},
    /// The enums that become a text, because AWS adds values often. In an answer each enum is a text.
    open_enums: []const []const u8 = &.{},

    const ShapeOptions = struct {
        name: []const u8,
        /// The members that a request or an answer must have, although the model does not require them.
        required: []const []const u8 = &.{},
        /// The lists that must have an item. An answer with an empty one is an error. `required` is not enough for a list,
        /// because the XML decoder makes an empty list from one that is not there. Only for the outermost structure of an
        /// answer.
        not_empty: []const []const u8 = &.{},
        /// The members that the type leaves out. A comment in operations.zon says why.
        omitted: []const []const u8 = &.{},
        /// When it is not empty, the only members that the type has.
        members: []const []const u8 = &.{},
        /// The members whose value goes in base64. The model says that they are texts.
        blobs: []const []const u8 = &.{},
        /// When it is not empty, the members that are not in it become one union: a request has exactly one of them.
        outside_union: []const []const u8 = &.{},
        /// The name of the union's field.
        union_name: []const u8 = "attribute",

        fn has(options: ShapeOptions, member: []const u8) bool {
            if (options.members.len > 0 and !contains(options.members, member)) return false;
            return !contains(options.omitted, member);
        }
    };
};

const usage = "usage: aws_types <folder of models> <operations.zon> <types.zig> <outputs.zig>\n";

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const arguments = try init.minimal.args.toSlice(arena);
    if (arguments.len != 5) {
        std.debug.print(usage, .{});
        std.process.exit(2);
    }
    const cwd: Io.Dir = .cwd();
    const zon = try cwd.readFileAllocOptions(init.io, arguments[2], arena, .limited(operations_bytes_max), .of(u8), 0);
    const operations = try std.zon.parse.fromSliceAlloc(Operations, arena, zon, null, .{});
    const model = try std.json.parseFromSliceLeaky(Value, arena, try read_model(init.io, arena, arguments[1], operations.model), .{});
    for (arguments[3..5], [_]Generator.Side{ .request, .answer }) |path, side| {
        var file: Io.Writer.Allocating = .init(arena);
        var generator: Generator = .{ .arena = arena, .shapes = model.object.get("shapes").?.object, .writer = &file.writer, .side = side };
        try generator.write_file(operations);
        try cwd.writeFile(init.io, .{ .sub_path = path, .data = file.written() });
    }
}

fn read_model(io: Io, arena: Allocator, folder: []const u8, path: []const u8) ![]const u8 {
    return Io.Dir.cwd().readFileAlloc(io, try std.fs.path.join(arena, &.{ folder, path }), arena, .limited(model_bytes_max));
}

const Generator = struct {
    arena: Allocator,
    /// Each shape of the model, under its shape ID, such as `com.amazonaws.ec2#Vpc`.
    shapes: Object,
    writer: *Io.Writer,
    side: Side = .request,
    protocol: Protocol = .ec2,
    open_enums: []const []const u8 = &.{},
    /// The IDs of the shapes that some operation uses, in the order of their first use.
    used_shapes: std.StringArrayHashMapUnmanaged(void) = .empty,

    /// How a request names its parameters, and an answer its XML elements. Smithy calls the two `ec2Query` and `awsQuery`.
    const Protocol = enum { ec2, query };

    /// The types of the requests go to types.zig, and those of the answers to outputs.zig. AWS can use one structure in
    /// both, with other names for its members.
    const Side = enum { request, answer };

    const Error = Allocator.Error || Io.Writer.Error || error{UnsupportedModel};

    fn write_file(generator: *Generator, operations: Operations) Error!void {
        const service_name, const service = try generator.find_service();
        const traits = service.get("traits").?.object;
        generator.protocol = if (traits.contains("aws.protocols#ec2Query")) .ec2 else if (traits.contains("aws.protocols#awsQuery")) .query else return error.UnsupportedModel;
        const namespace = service_name[0 .. std.mem.findScalar(u8, service_name, '#').? + 1];
        const structures = switch (generator.side) {
            .request => operations.structures,
            .answer => operations.outputs,
        };
        switch (generator.side) {
            .request => try generator.write_requests(namespace, service, operations),
            .answer => try generator.write_answers(namespace, operations.operations),
        }
        // The loop adds shapes to the list that it walks.
        var index: usize = 0;
        while (index < generator.used_shapes.count()) : (index += 1) try generator.write_shape(generator.used_shapes.keys()[index], structures);
        for (structures) |structure| {
            if (generator.used_shapes.contains(try std.mem.concat(generator.arena, u8, &.{ namespace, structure.name }))) continue;
            std.debug.print("no {t} has the structure {s}\n", .{ generator.side, structure.name });
            return error.UnsupportedModel;
        }
    }

    fn write_requests(generator: *Generator, namespace: []const u8, service: Object, operations: Operations) Error!void {
        try generator.writer.writeAll(
            \\//! The requests, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
            \\//! and not this file.
            \\const outputs = @import("outputs.zig");
            \\
        );
        for (operations.open_enums) |name| {
            if (generator.shapes.get(try std.mem.concat(generator.arena, u8, &.{ namespace, name }))) |shape| {
                if (kind_of(shape.object) == .@"enum") continue;
            }
            std.debug.print("the model has no enum {s}\n", .{name});
            return error.UnsupportedModel;
        }
        generator.open_enums = operations.open_enums;
        if (has_blobs(operations)) try generator.writer.writeAll("const Blob = @import(\"../blob.zig\").Blob;\n");
        try generator.writer.writeAll("\n");
        try generator.write_metadata(service);
        for (operations.operations) |operation| try generator.write_operation(namespace, operation);
    }

    /// Writes the start of the file, and adds the structure of each answer to `used_shapes`. `write_file` writes them.
    fn write_answers(generator: *Generator, namespace: []const u8, operations: []const Operations.ShapeOptions) Error!void {
        try generator.writer.writeAll(
            \\//! The answers, from AWS's model of the service. `zig build aws-types` writes this file: change operations.zon,
            \\//! and not this file.
            \\const xml = @import("stdx").encoding.xml;
            \\
        );
        for (operations) |operation| {
            if (generator.output_of(try generator.find_operation(namespace, operation.name))) |shape_id| try generator.used_shapes.put(generator.arena, shape_id, {});
        }
    }

    /// The ID of the structure that the answer has, or null when the answer only says that the request is done.
    fn output_of(generator: *const Generator, operation: Object) ?[]const u8 {
        const shape_id = operation.get("output").?.object.get("target").?.string;
        const shape = generator.shapes.get(shape_id) orelse return null;
        return if (shape.object.get("members").?.object.count() == 0) null else shape_id;
    }

    /// The name and the shape of the one service in the model.
    fn find_service(generator: *const Generator) error{UnsupportedModel}!struct { []const u8, Object } {
        for (generator.shapes.keys(), generator.shapes.values()) |name, value| {
            if (std.mem.eql(u8, value.object.get("type").?.string, "service")) return .{ name, value.object };
        }
        return error.UnsupportedModel;
    }

    /// Writes what is the same in every request to the service.
    fn write_metadata(generator: *Generator, service: Object) Error!void {
        const prefix = trait(service, "aws.api#service").?.object.get("endpointPrefix").?.string;
        const signing_name = trait(service, "aws.auth#sigv4").?.object.get("name").?.string;
        if (!std.mem.eql(u8, signing_name, prefix)) return error.UnsupportedModel;
        try generator.writer.print(
            \\pub const service_metadata = struct {{
            \\    /// The first part of the host. It is also the name of the service in a signature.
            \\    pub const endpoint_prefix = "{f}";
            \\    pub const api_version = "{f}";
            \\    /// The word before the number of a list element, as in `Tags.member.1.Key`.
            \\    pub const list_member_name: ?[]const u8 = {s};
            \\}};
            \\
        , .{ std.zig.fmtString(prefix), std.zig.fmtString(service.get("version").?.string), if (generator.protocol == .ec2) "null" else "\"member\"" });
    }

    fn write_operation(generator: *Generator, namespace: []const u8, operation: Operations.ShapeOptions) Error!void {
        const description = try generator.find_operation(namespace, operation.name);
        try generator.writer.print("\npub const {s} = struct {{\n", .{operation.name});
        const input = generator.target_of(description.get("input").?.object);
        // A request such as `GetCallerIdentity` has no parameters.
        if (input.get("members").?.object.count() > 0) {
            try generator.write_members(input, operation);
            try generator.writer.writeByte('\n');
        }
        try generator.writer.print("    pub const service = service_metadata;\n    pub const action = \"{s}\";\n", .{operation.name});
        if (generator.output_of(description)) |shape_id| {
            try generator.writer.print("    pub const Output = outputs.{f};\n", .{std.zig.fmtId(short_name(shape_id))});
        } else try generator.writer.writeAll("    pub const Output = void;\n");
        try generator.writer.writeAll("};\n");
    }

    fn find_operation(generator: *const Generator, namespace: []const u8, name: []const u8) Error!Object {
        const shape = generator.shapes.get(try std.mem.concat(generator.arena, u8, &.{ namespace, name })) orelse {
            std.debug.print("the model has no operation {s}\n", .{name});
            return error.UnsupportedModel;
        };
        return shape.object;
    }

    fn write_shape(generator: *Generator, shape_id: []const u8, structures: []const Operations.ShapeOptions) Error!void {
        const shape = generator.shapes.get(shape_id).?.object;
        const name = short_name(shape_id);
        if (kind_of(shape) == .@"enum") {
            try generator.writer.print("\npub const {f} = enum {{\n", .{std.zig.fmtId(name)});
            for (shape.get("members").?.object.values()) |member| {
                try generator.writer.print("    {f},\n", .{std.zig.fmtIdP(trait(member.object, "smithy.api#enumValue").?.string)});
            }
            return generator.writer.writeAll("};\n");
        }
        try generator.writer.print("\npub const {f} = struct {{\n", .{std.zig.fmtId(name)});
        const structure: Operations.ShapeOptions = for (structures) |known| {
            if (std.mem.eql(u8, known.name, name)) break known;
        } else .{ .name = name };
        try generator.write_members(shape, structure);
        try generator.writer.writeAll("};\n");
    }

    /// A member of a structure, as its Zig field.
    const Field = struct {
        name: []const u8,
        type: []const u8,
        wire_name: []const u8,
        constraint: ?[]const u8,
        is_required: bool,
    };

    fn write_members(generator: *Generator, structure: Object, settings: Operations.ShapeOptions) Error!void {
        const members = structure.get("members").?.object;
        if (members.count() == 0) return error.UnsupportedModel;
        for ([_][]const []const u8{ settings.required, settings.not_empty, settings.outside_union, settings.omitted, settings.members, settings.blobs }) |names| {
            try assert_members_exist(members, settings.name, names);
        }
        var fields: std.ArrayList(Field) = .empty;
        var choices: std.ArrayList(Field) = .empty;
        for (members.keys(), members.values()) |name, member| {
            if (!settings.has(name)) continue;
            const is_choice = settings.outside_union.len > 0 and !contains(settings.outside_union, name);
            try (if (is_choice) &choices else &fields).append(generator.arena, try generator.field_of(name, member.object, settings));
        }
        for (fields.items) |field| try generator.write_field(field);
        if (choices.items.len > 0) try generator.write_union(settings.union_name, choices.items);
        switch (generator.side) {
            .request => try generator.write_names_and_constraints(fields.items, "    "),
            .answer => {
                try generator.write_xml_names(fields.items);
                try generator.write_not_empty(settings.not_empty);
            },
        }
    }

    fn field_of(generator: *Generator, name: []const u8, member: Object, settings: Operations.ShapeOptions) Error!Field {
        return .{
            .name = try generator.snake_case(name),
            .type = if (contains(settings.blobs, name)) "Blob" else try generator.type_name(member),
            .wire_name = try generator.wire_name(name, member),
            .constraint = try generator.constraint_of(member),
            // The model marks the parameter that makes a second request harmless. AWS takes a request without it, and a
            // repeat of that one could make a second resource.
            .is_required = contains(settings.required, name) or trait(member, "smithy.api#required") != null or trait(member, "smithy.api#idempotencyToken") != null,
        };
    }

    /// Writes how the XML of an answer names the fields.
    fn write_xml_names(generator: *Generator, fields: []const Field) Error!void {
        try generator.writer.print("\n    pub const xml_name_style = .{s};\n", .{if (generator.protocol == .ec2) "camel_case" else "pascal_case"});
        var options: Io.Writer.Allocating = .init(generator.arena);
        for (fields) |field| try generator.write_xml_name(&options.writer, field);
        if (options.written().len > 0) try generator.writer.print("    pub const xml_fields: xml.Fields(@This()) = .{{\n{s}    }};\n", .{options.written()});
    }

    /// `Response.read` checks the lists that `not_empty` names.
    fn write_not_empty(generator: *Generator, names: []const []const u8) Error!void {
        if (names.len == 0) return;
        try generator.writer.writeAll("    pub const not_empty = .{");
        for (names, 0..) |name, index| try generator.writer.print("{s}\"{s}\"", .{ if (index == 0) "" else ", ", try generator.snake_case(name) });
        try generator.writer.writeAll("};\n");
    }

    /// Writes the name of a field that `xml_name_style` does not give, and the name of the items of a list.
    fn write_xml_name(generator: *const Generator, writer: *Io.Writer, field: Field) Error!void {
        const name = if (std.mem.eql(u8, field.wire_name, try generator.styled_name(field.name))) "" else try std.fmt.allocPrint(generator.arena, ".name = \"{f}\"", .{std.zig.fmtString(field.wire_name)});
        const item = if (is_list(field.type)) try std.fmt.allocPrint(generator.arena, ".item_name = \"{s}\"", .{generator.item_name()}) else "";
        if (name.len + item.len == 0) return;
        const comma = if (name.len > 0 and item.len > 0) ", " else "";
        try writer.print("        .{f} = .{{ {s}{s}{s} }},\n", .{ std.zig.fmtIdP(field.name), name, comma, item });
    }

    /// The name that `xml_name_style` gives a field.
    fn styled_name(generator: *const Generator, field: []const u8) Error![]const u8 {
        const buffer = try generator.arena.alloc(u8, field.len);
        const name = parameter_name.pascal_case(buffer, field);
        if (generator.protocol == .ec2) buffer[0] = std.ascii.toLower(buffer[0]);
        return name;
    }

    /// The name of each item in a list of an answer.
    fn item_name(generator: *const Generator) []const u8 {
        return if (generator.protocol == .ec2) "item" else "member";
    }

    /// Writes the members of which a request has exactly one.
    fn write_union(generator: *Generator, name: []const u8, choices: []const Field) Error!void {
        try generator.writer.print("    {f}: union(enum) {{\n", .{std.zig.fmtIdP(name)});
        for (choices) |choice| try generator.writer.print("        {f}: {s},\n", .{ std.zig.fmtIdP(choice.name), choice.type });
        try generator.write_names_and_constraints(choices, "        ");
        try generator.writer.writeAll("    },\n");
    }

    fn write_field(generator: *Generator, field: Field) Error!void {
        const before = if (field.is_required or is_list(field.type)) "" else "?";
        const after = if (field.is_required) "" else if (is_list(field.type)) " = &.{}" else " = null";
        try generator.writer.print("    {f}: {s}{s}{s},\n", .{ std.zig.fmtIdP(field.name), before, field.type, after });
    }

    /// Writes the names that `pascal_case` does not give, and the constraints.
    fn write_names_and_constraints(generator: *Generator, fields: []const Field, indent: []const u8) Error!void {
        var query_names: Io.Writer.Allocating = .init(generator.arena);
        var constraints: Io.Writer.Allocating = .init(generator.arena);
        for (fields) |field| {
            const buffer = try generator.arena.alloc(u8, field.name.len);
            const is_regular = std.mem.eql(u8, field.wire_name, parameter_name.pascal_case(buffer, field.name));
            if (!is_regular) try query_names.writer.print("{s}    .{f} = \"{f}\",\n", .{ indent, std.zig.fmtIdP(field.name), std.zig.fmtString(field.wire_name) });
            if (field.constraint) |constraint| try constraints.writer.print("{s}    .{f} = .{{ {s} }},\n", .{ indent, std.zig.fmtIdP(field.name), constraint });
        }
        for ([_][]const u8{ "query_names", "constraints" }, [_][]const u8{ query_names.written(), constraints.written() }) |name, entries| {
            if (entries.len > 0) try generator.writer.print("\n{s}pub const {s} = .{{\n{s}{s}}};\n", .{ indent, name, entries, indent });
        }
    }

    /// The `min` and the `max` of a member. For a text they count characters, and for a list elements. `element` has those of
    /// each element.
    fn constraint_of(generator: *Generator, member: Object) Error!?[]const u8 {
        const target = generator.target_of(member);
        var parts: std.ArrayList([]const u8) = .empty;
        for ([_][]const u8{ "smithy.api#length", "smithy.api#range" }) |name| {
            const bounds = trait(member, name) orelse trait(target, name) orelse continue;
            for ([_][]const u8{ "min", "max" }) |bound| {
                const number = bounds.object.get(bound) orelse continue;
                try parts.append(generator.arena, try std.fmt.allocPrint(generator.arena, ".{s} = {d}", .{ bound, number.integer }));
            }
        }
        if (target.get("member")) |element| {
            if (try generator.constraint_of(element.object)) |text| try parts.append(generator.arena, try std.fmt.allocPrint(generator.arena, ".element = .{{ {s} }}", .{text}));
        }
        return if (parts.items.len == 0) null else try std.mem.join(generator.arena, ", ", parts.items);
    }

    fn list_type_name(generator: *Generator, member: Object, element: Object) Error![]const u8 {
        if (generator.side == .answer) try generator.assert_item_name(member, element);
        // `list_member_name` is the one name for the elements of every list.
        if (generator.protocol == .query and (trait(element, "smithy.api#xmlName") != null or trait(member, "smithy.api#xmlFlattened") != null)) return error.UnsupportedModel;
        return std.mem.concat(generator.arena, u8, &.{ "[]const ", try generator.type_name(element) });
    }

    fn type_name(generator: *Generator, member: Object) Error![]const u8 {
        const target = generator.target_of(member);
        const shape_id = member.get("target").?.string;
        switch (kind_of(target) orelse return error.UnsupportedModel) {
            .boolean => return "bool",
            .integer => return "i32",
            .string => return "[]const u8",
            .long => return if (generator.side == .answer) "i64" else error.UnsupportedModel,
            // A date and a time as a text, such as `2026-12-31T20:00:00Z`.
            .timestamp => return if (generator.side == .answer) "[]const u8" else error.UnsupportedModel,
            .list => return generator.list_type_name(member, target.get("member").?.object),
            // AWS can add a value, and castor must still read the answer.
            .@"enum" => if (generator.side == .answer or contains(generator.open_enums, short_name(shape_id))) return "[]const u8",
            .structure => {},
        }
        try generator.used_shapes.put(generator.arena, shape_id, {});
        return std.fmt.allocPrint(generator.arena, "{f}", .{std.zig.fmtId(short_name(shape_id))});
    }

    /// Each list of an answer has an element around its items, and `item_name` is the name of each one.
    fn assert_item_name(generator: *const Generator, member: Object, element: Object) error{UnsupportedModel}!void {
        const name = if (trait(element, "smithy.api#xmlName")) |xml_name| xml_name.string else "member";
        if (!std.mem.eql(u8, name, generator.item_name()) or trait(member, "smithy.api#xmlFlattened") != null) return error.UnsupportedModel;
    }

    fn target_of(generator: *const Generator, member: Object) Object {
        return generator.shapes.get(member.get("target").?.string).?.object;
    }

    /// The name of a member in a request, or in the XML of an answer. In a request to EC2, `ec2QueryName` comes first, and
    /// the first letter of any other name becomes a capital.
    fn wire_name(generator: *const Generator, name: []const u8, member: Object) Error![]const u8 {
        const text = if (trait(member, "smithy.api#xmlName")) |xml_name| xml_name.string else name;
        if (generator.side == .answer or generator.protocol == .query) return text;
        if (trait(member, "aws.protocols#ec2QueryName")) |query_name| return query_name.string;
        return std.mem.concat(generator.arena, u8, &.{ &.{std.ascii.toUpper(text[0])}, text[1..] });
    }

    /// `VpcId` becomes `vpc_id`, and `VPCZoneIdentifier` becomes `vpc_zone_identifier`.
    fn snake_case(generator: *const Generator, name: []const u8) Error![]const u8 {
        var text: std.ArrayList(u8) = .empty;
        for (name, 0..) |byte, index| {
            if (index > 0 and is_start_of_word(name, index)) try text.append(generator.arena, '_');
            try text.append(generator.arena, std.ascii.toLower(byte));
        }
        return text.items;
    }
};

/// `VPCZoneIdentifier` has three words. The `N` of `TargetGroupARNs` and the `P` of `IPv6Address` start no word.
fn is_start_of_word(name: []const u8, index: usize) bool {
    if (!std.ascii.isUpper(name[index])) return false;
    if (!std.ascii.isUpper(name[index - 1])) return true;
    const rest = name[index + 1 ..];
    if (rest.len == 0 or !std.ascii.isLower(rest[0])) return false;
    return !std.mem.eql(u8, rest, "s") and !std.mem.startsWith(u8, name[index - 1 ..], "IPv");
}

/// A name in operations.zon that the model does not have is a mistake.
fn assert_members_exist(members: Object, structure: []const u8, names: []const []const u8) error{UnsupportedModel}!void {
    for (names) |name| {
        if (members.contains(name)) continue;
        std.debug.print("{s} has no member {s}\n", .{ structure, name });
        return error.UnsupportedModel;
    }
}

fn has_blobs(operations: Operations) bool {
    for ([_][]const Operations.ShapeOptions{ operations.operations, operations.structures }) |list| {
        for (list) |options| {
            if (options.blobs.len > 0) return true;
        }
    }
    return false;
}

/// `[]const u8` is a text, and no list.
fn is_list(zig_type: []const u8) bool {
    return std.mem.startsWith(u8, zig_type, "[]const ") and !std.mem.eql(u8, zig_type, "[]const u8");
}

/// The types that the requests and the answers have. Each other one stops the tool.
const Kind = enum { boolean, integer, long, string, timestamp, @"enum", list, structure };

fn kind_of(shape: Object) ?Kind {
    return std.meta.stringToEnum(Kind, shape.get("type").?.string);
}

/// Smithy keeps what it says about a shape or a member, besides its type, in traits.
fn trait(shape: Object, name: []const u8) ?Value {
    const traits = shape.get("traits") orelse return null;
    return traits.object.get(name);
}

/// `com.amazonaws.ec2#Vpc` becomes `Vpc`.
fn short_name(shape_id: []const u8) []const u8 {
    return shape_id[std.mem.findScalar(u8, shape_id, '#').? + 1 ..];
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |known| {
        if (std.mem.eql(u8, known, name)) return true;
    }
    return false;
}

test "where a word starts in a name" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const generator: Generator = .{ .arena = arena.allocator(), .shapes = .empty, .writer = undefined };
    for ([_][2][]const u8{
        .{ "CidrBlock", "cidr_block" },
        .{ "VPCZoneIdentifier", "vpc_zone_identifier" },
        .{ "TargetGroupARNs", "target_group_arns" },
        .{ "PrivateIPv4Address", "private_ipv4_address" },
        .{ "AssignIpv6AddressOnCreation", "assign_ipv6_address_on_creation" },
    }) |case| {
        try std.testing.expectEqualStrings(case[1], try generator.snake_case(case[0]));
    }
}
