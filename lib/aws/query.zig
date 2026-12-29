//! Writes a struct as the form body of AWS's Query protocol, which EC2, IAM, Elastic Load Balancing and Auto Scaling use.
//!
//! `cidr_block` of a struct is the parameter `CidrBlock`. A struct can give a field another name in `query_names`. A
//! list has one parameter for each element, with a number that starts at 1. So `tag_specifications` of
//! `ec2.CreateVpc` gives parameters such as `TagSpecification.1.Tag.2.Key`. An optional that is null gives no parameter,
//! and so does an empty list that has a default. A union gives the parameter that it holds.
//!
//! Smithy, the language of AWS's own models, calls these rules the protocol `ec2Query`. The protocol `awsQuery` of the
//! other services has one more word in a list, `list_member_name` of the service, as in `Tags.member.1.Key`.
const std = @import("std");
const colibri = @import("colibri");
const stdx = @import("stdx");
const Blob = @import("blob.zig").Blob;
const limits = @import("limits.zig");
const parameter_name = @import("parameter_name.zig");

const Writer = colibri.core.Writer;
/// `InvalidParameter`: a value is outside the limits that AWS's model gives it, a text with a limit is not UTF-8, or a list
/// that AWS requires is empty.
pub const Error = Writer.Error || error{InvalidParameter};

const Encoder = stdx.encoding.base64.Encoder;
/// The bytes that one step encodes. Base64 writes 3 bytes as 4 characters, so no step but the last one needs padding.
const base64_step_bytes = 3 * 16;

/// The smallest and the largest number, count of characters in a text, or count of elements in a list.
const Constraint = struct {
    min: i64 = 0,
    max: i64 = std.math.maxInt(i64),
    /// For each element of a list.
    element: ?struct { min: i64 = 0, max: i64 = std.math.maxInt(i64) } = null,
};

/// The name of a parameter. Each part points to the part before it.
const Name = struct {
    parent: ?*const Name,
    part: union(enum) { text: []const u8, number: usize },

    fn write(name: *const Name, writer: *Writer) Error!void {
        if (name.parent) |parent| {
            try parent.write(writer);
            try writer.write_byte('.');
        }
        switch (name.part) {
            .text => |text| try writer.write_bytes(text),
            .number => |number| try write_number(writer, number),
        }
    }
};

/// `service` is one such as `ec2.service`. Writes the name of the action, the version of the API and each field of `parameters`.
pub fn write_body(writer: *Writer, comptime service: type, action: []const u8, parameters: anytype) Error!void {
    try writer.write_bytes("Action=");
    try write_text(writer, action);
    try writer.write_bytes("&Version=");
    try write_text(writer, service.api_version);
    try write_fields(writer, service.list_member_name, null, parameters);
}

fn write_fields(writer: *Writer, comptime member_name: ?[]const u8, parent: ?*const Name, parameters: anytype) Error!void {
    const Type = @TypeOf(parameters);
    inline for (@typeInfo(Type).@"struct".fields) |field| {
        const value = @field(parameters, field.name);
        if (@typeInfo(field.type) == .@"union") {
            switch (value) {
                inline else => |held, tag| try write_field(writer, member_name, parent, field.type, @tagName(tag), false, held),
            }
        } else try write_field(writer, member_name, parent, Type, field.name, field.default_value_ptr != null, value);
    }
}

/// `Type` is the struct or the union that has the field.
fn write_field(writer: *Writer, comptime member_name: ?[]const u8, parent: ?*const Name, comptime Type: type, comptime field: []const u8, comptime has_default: bool, value: anytype) Error!void {
    // AWS sees no parameter for an empty list.
    if (is_empty_list(value)) return if (has_default) {} else error.InvalidParameter;
    try check_constraint(comptime constraint_of(Type, field), value);
    const name: Name = .{ .parent = parent, .part = .{ .text = comptime name_of(Type, field) } };
    try write_parameter(writer, member_name, &name, value);
}

fn write_parameter(writer: *Writer, comptime member_name: ?[]const u8, name: *const Name, value: anytype) Error!void {
    if (@TypeOf(value) == []const u8) return write_pair(writer, name, value);
    if (@TypeOf(value) == Blob) {
        try write_name(writer, name);
        return write_base64(writer, value.bytes);
    }
    switch (@typeInfo(@TypeOf(value))) {
        .optional => if (value) |present| try write_parameter(writer, member_name, name, present),
        .bool => try write_pair(writer, name, if (value) "true" else "false"),
        .@"enum" => try write_pair(writer, name, @tagName(value)),
        .int => {
            try write_name(writer, name);
            try write_number(writer, value);
        },
        .pointer => {
            const list: Name = if (member_name) |word| .{ .parent = name, .part = .{ .text = word } } else name.*;
            for (value, 1..) |element, number| {
                try write_parameter(writer, member_name, &.{ .parent = &list, .part = .{ .number = number } }, element);
            }
        },
        .@"struct" => try write_fields(writer, member_name, name, value),
        else => @compileError("a parameter cannot be a " ++ @typeName(@TypeOf(value))),
    }
}

fn is_empty_list(value: anytype) bool {
    const Type = @TypeOf(value);
    return @typeInfo(Type) == .pointer and Type != []const u8 and value.len == 0;
}

fn constraint_of(comptime Type: type, comptime field: []const u8) ?Constraint {
    if (!@hasDecl(Type, "constraints") or !@hasField(@TypeOf(Type.constraints), field)) return null;
    return fill(Constraint, @field(Type.constraints, field));
}

/// Gives each field that `declared` leaves out its default.
fn fill(comptime Type: type, comptime declared: anytype) Type {
    var filled: Type = .{};
    for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
        const value = @field(declared, field.name);
        @field(filled, field.name) = if (@typeInfo(@TypeOf(value)) == .@"struct") fill(@typeInfo(@FieldType(Type, field.name)).optional.child, value) else value;
    }
    return filled;
}

fn check_constraint(comptime constraint: ?Constraint, value: anytype) Error!void {
    const wanted = constraint orelse return;
    const Type = @TypeOf(value);
    if (@typeInfo(Type) == .optional) return check_constraint(constraint, value orelse return);
    if (wanted.element) |element| {
        for (value) |each| try check_constraint(.{ .min = element.min, .max = element.max }, each);
    }
    const size: i64 = if (@typeInfo(Type) == .int)
        value
    else if (Type == []const u8)
        @intCast(std.unicode.utf8CountCodepoints(value) catch return error.InvalidParameter)
    else
        @intCast(value.len);
    if (size < wanted.min or size > wanted.max) return error.InvalidParameter;
}

fn write_pair(writer: *Writer, name: *const Name, value: []const u8) Error!void {
    try write_name(writer, name);
    try write_text(writer, value);
}

fn write_name(writer: *Writer, name: *const Name) Error!void {
    try writer.write_byte('&');
    try name.write(writer);
    try writer.write_byte('=');
}

fn write_text(writer: *Writer, text: []const u8) Error!void {
    try colibri.http.uri.write_encoded(writer, text, .unreserved);
}

fn write_base64(writer: *Writer, bytes: []const u8) Error!void {
    var steps = std.mem.window(u8, bytes, base64_step_bytes, base64_step_bytes);
    while (steps.next()) |step| {
        var encoder: Encoder = undefined;
        // No CPU features: the bytes are few, and the caller does not have to detect the CPU.
        encoder.init(.{}, .{});
        var characters: [Encoder.encoded_len(base64_step_bytes, true)]u8 = undefined;
        const count = encoder.encode_all(step, &characters) catch unreachable;
        try write_text(writer, characters[0..count]);
    }
}

fn write_number(writer: *Writer, number: anytype) Error!void {
    var digits: [limits.digits_max]u8 = undefined;
    try writer.write_bytes(std.fmt.bufPrint(&digits, "{d}", .{number}) catch unreachable);
}

/// The name of a field's parameter.
fn name_of(comptime Type: type, comptime field: []const u8) []const u8 {
    if (@hasDecl(Type, "query_names") and @hasField(@TypeOf(Type.query_names), field)) return @field(Type.query_names, field);
    comptime var buffer: [field.len]u8 = undefined;
    // Each byte is one step, and a request can have 35 fields.
    @setEvalBranchQuota(20_000);
    const name = (comptime parameter_name.pascal_case(&buffer, field)[0..].*);
    return &name;
}

const test_service = struct {
    const api_version = "2016-11-15";
    const list_member_name = null;
};

fn expect_body(expected: []const u8, parameters: anytype) !void {
    var buffer: [512]u8 = undefined;
    var writer: Writer = .init(&buffer);
    try write_body(&writer, test_service, "Act", parameters);
    try std.testing.expectEqualStrings(expected, writer.written());
}

test "each type of a field has its form" {
    const Mode = enum { @"block-ingress" };
    const Parameters = struct { ipv6_cidr_block: []const u8, max_results: u32, dry_run: bool, mode: Mode, next_token: ?[]const u8 = null };
    try expect_body(
        "Action=Act&Version=2016-11-15&Ipv6CidrBlock=fd00%3A%3A%2F64&MaxResults=1000&DryRun=false&Mode=block-ingress",
        Parameters{ .ipv6_cidr_block = "fd00::/64", .max_results = 1000, .dry_run = false, .mode = .@"block-ingress" },
    );
}

test "a list counts from 1, and a name has each part before it" {
    const Inner = struct {
        names: []const []const u8,
        pub const query_names = .{ .names = "Name" };
    };
    const Parameters = struct { outer: []const Inner, last: struct { value: bool } };
    try expect_body(
        "Action=Act&Version=2016-11-15&Outer.1.Name.1=a&Outer.1.Name.2=b&Outer.2.Name.1=c&Last.Value=true",
        Parameters{ .outer = &.{ .{ .names = &.{ "a", "b" } }, .{ .names = &.{"c"} } }, .last = .{ .value = true } },
    );
}

test "the elements of a list have a name in most services" {
    const service = struct {
        const api_version = "2010-05-08";
        const list_member_name = "member";
    };
    const Tag = struct { key: []const u8 };
    const Parameters = struct { tags: []const Tag, empty: []const Tag = &.{} };
    var buffer: [256]u8 = undefined;
    var writer: Writer = .init(&buffer);
    try write_body(&writer, service, "Act", Parameters{ .tags = &.{ .{ .key = "a" }, .{ .key = "b" } } });
    try std.testing.expectEqualStrings("Action=Act&Version=2010-05-08&Tags.member.1.Key=a&Tags.member.2.Key=b", writer.written());
}

test "a value cannot add a parameter" {
    try expect_body("Action=Act&Version=2016-11-15&Name=a%26B%3Dc%20%2B%C3%A9", struct { name: []const u8 }{ .name = "a&B=c +é" });
}

test "bytes go in base64" {
    for ([_][2][]const u8{ .{ "", "" }, .{ "a", "YQ%3D%3D" }, .{ "ab", "YWI%3D" }, .{ "abc\xff\xef\xff", "YWJj%2F%2B%2F%2F" }, .{ "a" ** 49, "YWFh" ** 16 ++ "YQ%3D%3D" } }) |case| {
        var expected: [128]u8 = undefined;
        try expect_body(
            try std.fmt.bufPrint(&expected, "Action=Act&Version=2016-11-15&UserData={s}", .{case[1]}),
            struct { user_data: ?Blob }{ .user_data = .{ .bytes = case[0] } },
        );
    }
}

test "a value outside its limits is an error" {
    const Parameters = struct {
        max_results: ?i32 = null,
        name: []const u8 = "é",
        ids: []const []const u8,
        tags: []const []const u8 = &.{},
        pub const constraints = .{ .max_results = .{ .min = 5, .max = 1000 }, .name = .{ .min = 1, .max = 1 }, .ids = .{ .max = 2 }, .tags = .{ .min = 1, .max = 1, .element = .{ .min = 1, .max = 2 } } };
    };
    var buffer: [256]u8 = undefined;
    const ids: []const []const u8 = &.{"a"};
    for ([_]Parameters{ .{ .ids = ids }, .{ .ids = ids, .max_results = 5 }, .{ .ids = ids, .max_results = 1000 }, .{ .ids = ids, .tags = &.{"éé"} } }) |parameters| {
        var writer: Writer = .init(&buffer);
        try write_body(&writer, test_service, "Act", parameters);
    }
    for ([_]Parameters{
        .{ .ids = ids, .max_results = 4 },
        .{ .ids = ids, .max_results = 1001 },
        .{ .ids = ids, .name = "" },
        .{ .ids = ids, .name = "éé" },
        .{ .ids = &.{} },
        .{ .ids = &.{ "a", "b", "c" } },
        .{ .ids = ids, .tags = &.{ "a", "b" } },
        .{ .ids = ids, .tags = &.{""} },
        .{ .ids = ids, .tags = &.{"abc"} },
    }) |parameters| {
        var writer: Writer = .init(&buffer);
        try std.testing.expectError(error.InvalidParameter, write_body(&writer, test_service, "Act", parameters));
    }
}

test "a body that does not fit is an error" {
    var buffer: [32]u8 = undefined;
    var writer: Writer = .init(&buffer);
    try std.testing.expectError(error.NoSpaceLeft, write_body(&writer, test_service, "Act", .{ .name = @as([]const u8, "abc") }));
}
