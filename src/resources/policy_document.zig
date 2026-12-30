//! The JSON text of an IAM policy, as castor writes it for AWS.
const std = @import("std");
const iam = @import("iam.zig");

const Writer = std.Io.Writer;
const Stringify = std.json.Stringify;

/// A statement with the names and the order of the JSON text.
const JsonStatement = struct {
    Effect: iam.Effect,
    Principal: ?struct { Service: []const u8 },
    Action: []const []const u8,
    Resource: ?[]const []const u8,

    fn from(statement: iam.Statement) JsonStatement {
        return .{
            .Effect = statement.effect,
            .Principal = if (statement.principal_service) |service| .{ .Service = service } else null,
            .Action = statement.actions,
            .Resource = if (statement.resources.len > 0) statement.resources else null,
        };
    }
};

/// Writes the policy with no white space between its parts, and in ASCII alone. A resource keeps its own spaces.
pub fn write(statements: []const iam.Statement, writer: *Writer) Writer.Error!void {
    var json: Stringify = .{ .writer = writer, .options = .{ .escape_unicode = true, .emit_null_optional_fields = false } };
    try json.beginObject();
    try json.objectField("Version");
    try json.write("2012-10-17");
    try json.objectField("Statement");
    try json.beginArray();
    for (statements) |statement| try json.write(JsonStatement.from(statement));
    try json.endArray();
    try json.endObject();
}

/// The characters that count for AWS's limits, which leave out white space.
pub fn count_characters(statements: []const iam.Statement) usize {
    var buffer: [256]u8 = undefined;
    var counter: Writer.Discarding = .init(&buffer);
    // The writer keeps nothing, so it always has space.
    write(statements, &counter.writer) catch unreachable;
    var spaces: usize = 0;
    for (statements) |statement| {
        for (statement.resources) |resource| spaces += std.mem.countScalar(u8, resource, ' ');
    }
    return @intCast(counter.fullCount() - spaces);
}

test "the text of a policy, and its count" {
    const statements = [_]iam.Statement{
        .{ .actions = &.{ "s3:GetObject", "s3:PutObject" }, .resources = &.{"arn:aws:s3:::files/a b"} },
        .{ .effect = .Deny, .actions = &.{"sts:AssumeRole"}, .principal_service = "ec2.amazonaws.com" },
    };
    const expected =
        \\{"Version":"2012-10-17","Statement":[
    ++
        \\{"Effect":"Allow","Action":["s3:GetObject","s3:PutObject"],"Resource":["arn:aws:s3:::files/a b"]},
    ++
        \\{"Effect":"Deny","Principal":{"Service":"ec2.amazonaws.com"},"Action":["sts:AssumeRole"]}]}
    ;
    var buffer: [512]u8 = undefined;
    var writer: Writer = .fixed(&buffer);
    try write(&statements, &writer);
    try std.testing.expectEqualStrings(expected, writer.buffered());
    try std.testing.expectEqual(expected.len - 1, count_characters(&statements));
}
