//! Compares the body of a request with the parameters that it must have, for the tests.
const std = @import("std");
const colibri = @import("colibri");
const query = @import("query.zig");

const QueryParameters = colibri.http.QueryParameters;

pub fn expect_body(expected: []const QueryParameters.Pair, operation: anytype) !void {
    const Operation = @TypeOf(operation);
    var buffer: [1024]u8 = undefined;
    var writer: colibri.core.Writer = .init(&buffer);
    try query.write_body(&writer, Operation.service, Operation.action, operation);

    var parameters: QueryParameters = .{};
    var storage: [1024]u8 = undefined;
    try parameters.read(writer.written(), &storage);
    try std.testing.expectEqual(expected.len, parameters.count);
    for (expected, parameters.names[0..expected.len], parameters.values[0..expected.len]) |pair, name, value| {
        try std.testing.expectEqualStrings(pair.name, name);
        try std.testing.expectEqualStrings(pair.value, value);
    }
}
