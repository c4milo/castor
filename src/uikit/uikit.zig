//! uikit: the styles and the shared parts of what castor prints. It has a style for each role of a text, and the parts that the commands
//! share: a title, a position, a key, a summary, and an error message.
//!
//! It knows nothing about castor or AWS, and it does no I/O. The words are the same with and without colors. Colors add a
//! vertical line in the indentation, and a check mark before the summary.
const std = @import("std");
const components = @import("components.zig");
const error_message = @import("error_message.zig");
const visible_text = @import("visible_text.zig");

pub const Call = error_message.Call;
pub const Canvas = @import("canvas.zig").Canvas;
pub const columns_of = visible_text.columns_of;
pub const Count = components.Count;
pub const Error = std.Io.Terminal.SetColorError;
pub const ErrorMessage = error_message.ErrorMessage;
pub const Key = components.Key;
pub const Place = error_message.Place;
pub const Position = components.Position;
pub const SourceExcerpt = @import("source_excerpt.zig").SourceExcerpt;
pub const Summary = components.Summary;
pub const Title = components.Title;
pub const VisibleText = visible_text.VisibleText;

test {
    std.testing.refAllDecls(@This());
    _ = @import("text_lines.zig");
}
