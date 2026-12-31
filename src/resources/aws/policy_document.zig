//! The JSON text of an IAM policy, as castor writes it for AWS.
const std = @import("std");
const alondra = @import("alondra");
const condition = @import("condition.zig");
const limits = @import("../../limits.zig");
const ResourceList = @import("../resource_list.zig").ResourceList;
const Scope = @import("../scope.zig").Scope;
const statement_module = @import("statement.zig");

const Principal = statement_module.Principal;
const Statement = statement_module.Statement;
const Stringify = std.json.Stringify;
const Writer = std.Io.Writer;

/// The longest ARN of a principal that a file declares is that of a role: its start, its path and its name.
const arn_bytes_max = 64 + limits.iam_path_characters_max + limits.role_name_characters_max;

/// Writes the policy with no white space between its parts, and in ASCII alone. A text keeps its own spaces.
pub fn write(resources: *const ResourceList, statements: []const Statement, writer: *Writer) Writer.Error!void {
    var json: Stringify = .{ .writer = writer, .options = .{ .escape_unicode = true } };
    try json.beginObject();
    try json.objectField("Version");
    try json.write("2012-10-17");
    try json.objectField("Statement");
    try json.beginArray();
    for (statements) |statement| try write_statement(&json, resources, statement);
    try json.endArray();
    try json.endObject();
}

fn write_statement(json: *Stringify, resources: *const ResourceList, statement: Statement) Writer.Error!void {
    try json.beginObject();
    if (statement.sid) |sid| {
        try json.objectField("Sid");
        try json.write(sid);
    }
    try json.objectField("Effect");
    try json.write(statement.effect);
    if (statement.has_principal()) {
        try json.objectField("Principal");
        try write_principals(json, resources, statement);
    }
    inline for (.{ .{ "Action", "actions" }, .{ "NotAction", "not_actions" }, .{ "Resource", "resources" }, .{ "NotResource", "not_resources" } }) |names| {
        const texts = @field(statement, names[1]);
        if (texts.len > 0) {
            try json.objectField(names[0]);
            try json.write(texts);
        }
    }
    if (statement.conditions.entries.len > 0) {
        try json.objectField("Condition");
        try write_conditions(json, statement.conditions);
    }
    try json.endObject();
}

fn write_principals(json: *Stringify, resources: *const ResourceList, statement: Statement) Writer.Error!void {
    const principals = if (statement.principal_service != null) &[_]Principal{.{ .service = statement.principal_service }} else statement.principals;
    try json.beginObject();
    for (std.enums.values(Principal.Kind)) |kind| {
        var count_of_kind: usize = 0;
        for (principals) |principal| count_of_kind += @intFromBool(principal.kind() == kind);
        if (count_of_kind == 0) continue;
        try json.objectField(@tagName(kind));
        if (count_of_kind > 1) try json.beginArray();
        try write_kind(json, resources, principals, kind);
        if (count_of_kind > 1) try json.endArray();
    }
    try json.endObject();
}

fn write_kind(json: *Stringify, resources: *const ResourceList, principals: []const Principal, kind: Principal.Kind) Writer.Error!void {
    for (principals) |principal| {
        if (principal.kind() == kind) try write_principal(json, resources, principal);
    }
}

fn write_principal(json: *Stringify, resources: *const ResourceList, principal: Principal) Writer.Error!void {
    if (principal.service orelse principal.aws orelse principal.federated) |text| return json.write(text);
    var buffer: [arn_bytes_max]u8 = undefined;
    var arn: Writer = .fixed(&buffer);
    // The checks of the resources limit each part of the ARN.
    principal.write_arn(resources, &arn) catch unreachable;
    try json.write(arn.buffered());
}

fn write_conditions(json: *Stringify, conditions: condition.Conditions) Writer.Error!void {
    try json.beginObject();
    for (conditions.entries) |operator| {
        try json.objectField(operator.key);
        try json.beginObject();
        for (operator.value.entries) |key| {
            try json.objectField(key.key);
            try json.write(key.value);
        }
        try json.endObject();
    }
    try json.endObject();
}

/// The size of the JSON text.
pub const Size = struct {
    bytes: usize,
    /// The characters that count for IAM's limits, which leave out white space.
    characters: usize,
};

pub fn count(resources: *const ResourceList, statements: []const Statement) Size {
    // Without a buffer, the counter gets each text at once, so no flush is necessary.
    var counting: Writer.Hashing(Counter) = .initHasher(.{}, &.{});
    // The counter keeps no text, so a write cannot fail.
    write(resources, statements, &counting.writer) catch unreachable;
    return .{ .bytes = counting.hasher.bytes, .characters = counting.hasher.bytes - counting.hasher.spaces };
}

pub fn check_characters(scope: Scope, parameter: []const u8, characters: usize, characters_max: usize) alondra.Error!void {
    if (characters > characters_max) return scope.refuse(parameter, "the JSON has {d} characters in total, without white space, and the limit is {d}", .{ characters, characters_max });
}

/// Has the form of a hasher, so that a writer of std can give it the text.
const Counter = struct {
    bytes: usize = 0,
    spaces: usize = 0,

    pub fn update(counter: *Counter, text: []const u8) void {
        counter.bytes += text.len;
        counter.spaces += std.mem.countScalar(u8, text, ' ');
    }
};

test "the text of a policy, and its count" {
    var resources: ResourceList = try .init(std.testing.allocator, undefined); // it declares no aws_image
    defer resources.deinit(std.testing.allocator);
    resources.providers.aws.accounts.appendAssumeCapacity(.{ .name = "a", .id = "111122223333" });
    const statements = [_]Statement{
        .{ .actions = &.{ "s3:GetObject", "s3:PutObject" }, .resources = &.{"arn:aws:s3:::files/a b"} },
        .{ .effect = .Deny, .actions = &.{"sts:AssumeRole"}, .principal_service = "ec2.amazonaws.com" },
        .{
            .sid = "All",
            .principals = &.{ .{ .service = "ec2.amazonaws.com" }, .{ .account = .{ .index = 0 } }, .{ .aws = "*" }, .{ .federated = "accounts.google.com" } },
            .not_actions = &.{"s3:*"},
            .not_resources = &.{"*"},
            .conditions = .{ .entries = &.{.{ .key = "StringLike", .value = .{ .entries = &.{.{ .key = "aws:ResourceTag/cost center", .value = &.{ "\u{e9}", "b" } }} } }} },
        },
    };
    const expected =
        \\{"Version":"2012-10-17","Statement":[
    ++
        \\{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject"],"Resource":["arn:aws:s3:::files/a b"]},
    ++
        \\{"Effect":"Deny","Principal":{"Service":"ec2.amazonaws.com"},"Action":["sts:AssumeRole"]},
    ++
        \\{"Sid":"All","Effect":"Allow","Principal":{"AWS":["arn:aws:iam::111122223333:root","*"],"Federated":"accounts.google.com","Service":"ec2.amazonaws.com"},
    ++
        \\"NotAction":["s3:*"],"NotResource":["*"],"Condition":{"StringLike":{"aws:ResourceTag/cost center":["\u00e9","b"]}}}]}
    ;
    var buffer: [1024]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write(&resources, &statements, &writer);
    try std.testing.expectEqualStrings(expected, writer.buffered());
    try std.testing.expectEqual(Size{ .bytes = expected.len, .characters = expected.len - 2 }, count(&resources, &statements));
}
