//! uikit: the looks of what castor prints. It has a style for each role of a text, and the parts that the commands
//! share: a title, a position, a key, and a summary.
//!
//! It knows nothing about castor or AWS, and it does no I/O. It writes the same words and columns with and without colors.
//! Colors add only a rail in the indentation, and a mark before the summary.
const std = @import("std");
const components = @import("components.zig");
const visible_text = @import("visible_text.zig");

pub const Canvas = @import("canvas.zig").Canvas;
pub const columns_of = visible_text.columns_of;
pub const Count = components.Count;
pub const Error = std.Io.Terminal.SetColorError;
pub const Key = components.Key;
pub const Position = components.Position;
pub const Style = @import("canvas.zig").Style;
pub const Summary = components.Summary;
pub const Title = components.Title;
pub const VisibleText = visible_text.VisibleText;

test {
    std.testing.refAllDecls(@This());
}
