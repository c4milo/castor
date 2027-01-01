//! The parts of the schemas of DMTF that this library reads. A BMC can leave out nearly every property, or give null.
const std = @import("std");

pub const Link = struct { @"@odata.id": []const u8 };

pub const ServiceRoot = struct {
    Systems: ?Link = null,
    Links: ?struct { Sessions: ?Link = null } = null,
};

pub const Collection = struct {
    Members: ?[]const Link = null,
    @"Members@odata.nextLink": ?[]const u8 = null,
};

pub const ComputerSystem = struct {
    SerialNumber: ?[]const u8 = null,
    UUID: ?[]const u8 = null,
    Manufacturer: ?[]const u8 = null,
    PowerState: ?[]const u8 = null,
    Boot: ?Boot = null,
    VirtualMedia: ?Link = null,
    Links: ?struct { ManagedBy: ?[]const Link = null } = null,
    Actions: ?struct { @"#ComputerSystem.Reset": ?Reset = null } = null,
    @"@Redfish.Settings": ?struct { SettingsObject: ?Link = null } = null,
};

pub const Boot = struct {
    BootSourceOverrideEnabled: ?[]const u8 = null,
    BootSourceOverrideTarget: ?[]const u8 = null,
    BootSourceOverrideMode: ?[]const u8 = null,
    @"BootSourceOverrideTarget@Redfish.AllowableValues": ?[]const []const u8 = null,
};

pub const Reset = struct {
    target: []const u8,
    @"ResetType@Redfish.AllowableValues": ?[]const []const u8 = null,
};

pub const Manager = struct {
    VirtualMedia: ?Link = null,
    Links: ?struct { ManagerForServers: ?[]const Link = null } = null,
};

pub const VirtualMedia = struct {
    MediaTypes: ?[]const []const u8 = null,
    Image: ?[]const u8 = null,
    Inserted: ?bool = null,
    Actions: ?struct {
        @"#VirtualMedia.InsertMedia": ?Action = null,
        @"#VirtualMedia.EjectMedia": ?Action = null,
    } = null,

    pub const Action = struct { target: []const u8 };

    /// The URL of the image in the drive, or null for an empty drive. Some BMCs keep the last URL after they eject it, or give
    /// an empty text.
    pub fn inserted_image(media: VirtualMedia) ?[]const u8 {
        if (media.Inserted) |is_inserted| if (!is_inserted) return null;
        const image = media.Image orelse return null;
        return if (image.len == 0) null else image;
    }
};

/// The body of a refused request.
pub const ErrorAnswer = struct {
    @"error": ?struct {
        message: ?[]const u8 = null,
        @"@Message.ExtendedInfo": ?[]const struct {
            Message: ?[]const u8 = null,
            /// Such as `Base.1.8.PropertyNotWritable`.
            MessageId: ?[]const u8 = null,
        } = null,
    } = null,

    /// The most exact text. The standard one is often only "A general error has occurred".
    pub fn text(answer: ErrorAnswer) ?[]const u8 {
        const failure = answer.@"error" orelse return null;
        for (failure.@"@Message.ExtendedInfo" orelse &.{}) |information| {
            if (information.Message orelse information.MessageId) |exact| return exact;
        }
        return failure.message;
    }
};

test "the image in a drive" {
    try std.testing.expectEqualStrings("a", (VirtualMedia{ .Image = "a", .Inserted = true }).inserted_image().?);
    try std.testing.expectEqualStrings("a", (VirtualMedia{ .Image = "a" }).inserted_image().?);
    for ([_]VirtualMedia{ .{}, .{ .Image = "a", .Inserted = false }, .{ .Image = "", .Inserted = true } }) |media| try std.testing.expect(media.inserted_image() == null);
}

test "the words of a refusal" {
    const failure = struct {
        fn text(comptime information: []const u8) !?[]const u8 {
            const parsed = try std.json.parseFromSlice(ErrorAnswer, std.testing.allocator, "{\"error\":{\"message\":\"See ExtendedInfo\",\"@Message.ExtendedInfo\":" ++ information ++ "}}", .{});
            defer parsed.deinit();
            // The texts are parts of the constant.
            return parsed.value.text();
        }
    };
    try std.testing.expectEqualStrings("a", (try failure.text("[{\"MessageId\":\"b\",\"Message\":\"a\"}]")).?);
    try std.testing.expectEqualStrings("b", (try failure.text("[{\"MessageId\":\"b\"}]")).?);
    try std.testing.expectEqualStrings("See ExtendedInfo", (try failure.text("null")).?);
}
