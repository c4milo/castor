//! uikit: the styles and the shared parts of what castor prints. It has a style for each role of a text, and the parts that the commands
//! share: a title, a position, a key, a detail, a summary, the shares of a total, and an error message.
//!
//! It knows nothing about castor or AWS, and it does no I/O. The words are the same with and without colors. Colors add
//! lines beside and above the text, a bar for the counts, and a mark before the summary and before each good result.
const std = @import("std");
const components = @import("components.zig");
const error_message = @import("error_message.zig");
const visible_text = @import("visible_text.zig");

pub const Call = error_message.Call;
pub const Canvas = @import("canvas.zig").Canvas;
pub const Style = @import("canvas.zig").Style;
pub const ColumnCounter = visible_text.ColumnCounter;
pub const columns_in = visible_text.columns_in;
pub const columns_of = visible_text.columns_of;
pub const Count = components.Count;
pub const Detail = components.Detail;
pub const Error = std.Io.Terminal.SetColorError;
pub const ErrorMessage = error_message.ErrorMessage;
pub const Key = components.Key;
pub const Place = error_message.Place;
pub const Position = components.Position;
pub const Shares = @import("shares.zig").Shares;
pub const SourceExcerpt = @import("source_excerpt.zig").SourceExcerpt;
pub const Summary = components.Summary;
pub const TextLines = @import("text_lines.zig").TextLines;
pub const Title = components.Title;
pub const VisibleText = visible_text.VisibleText;

test {
    std.testing.refAllDecls(@This());
    _ = @import("text_lines.zig");
}
