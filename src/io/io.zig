//! io: what castor does outside its own memory. It reads the Starlark files and the files of an image, writes an image, and
//! sends signed requests to an emulator of AWS. It knows nothing about the command line.
pub const aws_client = @import("aws_client.zig");
pub const image_layout = @import("image_layout.zig");
pub const LayerFiles = @import("layer_files.zig").LayerFiles;
pub const source_files = @import("source_files.zig");

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = @import("castor");
    _ = aws_client;
    _ = image_layout;
    _ = source_files;
    _ = @import("layer_files_test.zig");
}
