//! Prints each region of src/aws/region.zig in one line: its name, its partition and the end of its hosts.
//! tools/aws_update.sh compares the lines with those of AWS.
const std = @import("std");
const region = @import("region");

pub fn main(init: std.process.Init) !void {
    var buffer: [4096]u8 = undefined;
    var output = std.Io.File.stdout().writer(init.io, &buffer);
    for (region.all) |each| {
        try output.interface.print("{s} {t} {s}\n", .{ each.name, each.partition, each.partition.dns_suffix() });
    }
    try output.interface.flush();
}
