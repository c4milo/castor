//! The parameter that a field gives when it has no other name. `query.zig` and the tool that writes the types both use it.
const std = @import("std");

/// `cidr_block` becomes `CidrBlock`. The buffer needs as many bytes as `field` has.
pub fn pascal_case(buffer: []u8, field: []const u8) []const u8 {
    var len: usize = 0;
    var starts_word = true;
    for (field) |byte| {
        if (byte != '_') {
            buffer[len] = if (starts_word) std.ascii.toUpper(byte) else byte;
            len += 1;
        }
        starts_word = byte == '_';
    }
    return buffer[0..len];
}

test "the name of a parameter" {
    var buffer: [32]u8 = undefined;
    try std.testing.expectEqualStrings("CidrBlock", pascal_case(&buffer, "cidr_block"));
    try std.testing.expectEqualStrings("Ipv6Address", pascal_case(&buffer, "ipv6_address"));
}
