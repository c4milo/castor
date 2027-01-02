//! Writes what `castor apply` and `castor run` do with the ISO image of a host, for a person or for a program to read.
const std = @import("std");
const alondra = @import("alondra");
const JsonShow = @import("json_show.zig").JsonShow;
const json_lines = @import("json_lines.zig");
const uikit = @import("uikit");

const Configuration = @import("configuration.zig").Configuration;
const Entry = @import("resources/resource_list.zig").ResourceList.Entry;
const Error = json_lines.Error;
const Line = json_lines.Line;
const RedfishService = @FieldType(@import("resources/redfish/redfish.zig").Resource, "service");
const VirtualMedia = @FieldType(@import("resources/redfish/redfish.zig").Resource, "virtual_media");
const VisibleText = uikit.VisibleText;
const Writer = std.Io.Writer;

/// What is in a drive that does not have the image of the files.
pub const OldImage = union(enum) {
    /// The drive is empty.
    none,
    /// The URL can have a password.
    hidden,
    url: []const u8,
};

/// What castor shows in place of a hidden URL.
pub const hidden_image = "(hidden URL, because it can have a password)";

pub const ImageChangeShow = struct {
    configuration: *const Configuration,
    writer: *Writer,
    /// Null for text.
    json: ?JsonShow,

    /// `index` is the position of the `redfish.virtual_media` in the `ResourceList`.
    pub fn show(output: ImageChangeShow, index: usize, old: OldImage) Error!void {
        const entry = &output.configuration.resources.entries.items[index];
        const media = entry.as(VirtualMedia).?;
        const host = output.configuration.resources.get(media.system).name;
        if (output.json) |json| return output.show_json(json, entry, media, host, old);
        const verb = if (old == .none) "inserted" else "replaced";
        try output.writer.print("{f}: {s} ", .{ VisibleText{ .text = host }, verb });
        switch (old) {
            .none => {},
            .hidden => try output.writer.writeAll(hidden_image ++ " with "),
            .url => |url| try output.writer.print("{f} with ", .{VisibleText{ .text = url }}),
        }
        try output.writer.print("{f}\n", .{VisibleText{ .text = media.image }});
    }

    fn show_json(output: ImageChangeShow, json: JsonShow, entry: *const Entry, media: VirtualMedia, host: []const u8, old: OldImage) Error!void {
        var line: Line = try .start(output.writer, "change");
        try json.heading(&line, "redfish.virtual_media", media, &entry.trace);
        try line.member("host", host);
        try line.member("operation", if (old == .none) "insert" else "replace");
        try line.name("previous_image");
        if (old == .url) try line.exact(old.url) else try line.json.write(null);
        try line.member("is_previous_image_hidden", old == .hidden);
        try line.name("image");
        try line.exact(media.image);
        try line.end();
    }

    /// `changed` counts the drives that castor changed.
    pub fn end(output: ImageChangeShow, changed: usize, same: usize) Error!void {
        if (output.json != null) {
            var line: Line = try .start(output.writer, "summary");
            try line.member("changed", changed);
            try line.member("same", same);
            return line.end();
        }
        try output.writer.print("{d} changed, {d} unchanged. castor restarted no host\n", .{ changed, same });
    }
};

/// Writes that a host restarts, and boots once from its image.
pub fn show_boot(writer: *Writer, is_json: bool, host: []const u8, image: []const u8, reset_type: []const u8) Error!void {
    if (is_json) {
        var line: Line = try .start(writer, "action");
        try line.member("action", "boot_iso");
        try line.member("host", host);
        try line.name("image");
        try line.exact(image);
        try line.member("reset_type", reset_type);
        return line.end();
    }
    const noun = if (std.mem.eql(u8, reset_type, "On")) "start" else "restart";
    try writer.print("{f}: the BMC accepted the {s} ({s}). The next boot starts from {f}\n", .{ VisibleText{ .text = host }, noun, reset_type, VisibleText{ .text = image } });
    try writer.writeAll("A BMC cannot say which system started, so look at the console of the host\n");
}

/// Writes that a BMC may use a key exchange that is not post-quantum.
pub fn show_classical_key_exchange(writer: *Writer, json: ?JsonShow, service: RedfishService, trace: *const alondra.StackTrace) Error!void {
    if (json) |lines| {
        var line: Line = try .start(writer, "warning");
        try line.member("kind", "classical_key_exchange");
        try line.member("message", classical_key_exchange);
        try lines.heading(&line, "redfish.service", service, trace);
        return line.end();
    }
    try writer.print("{f}: " ++ classical_key_exchange ++ "\n", .{VisibleText{ .text = service.name }});
}

const classical_key_exchange = "allow_classical_key_exchange lets this BMC use a key exchange that a quantum computer could break";
