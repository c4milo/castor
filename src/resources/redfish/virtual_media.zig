//! `redfish.virtual_media`: an ISO image in the virtual CD drive of a host. The BMC reads the image over the network.
const alondra = @import("alondra");
const ComputerSystem = @import("computer_system.zig").ComputerSystem;
const dique = @import("dique");
const limits = @import("../../limits.zig");
const scope_module = @import("../scope.zig");
const url_module = @import("url.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

pub const VirtualMedia = struct {
    system: alondra.Handle(ComputerSystem),
    /// The URL of the ISO image, such as `https://images.example.com/web.iso`. The BMC must be able to open it.
    image: []const u8,

    pub const rules = .{ .image = Rule{ .text = .{ .characters_max = limits.redfish_image_characters_max } } };

    /// A host has one ISO image at most, so that its boot from a CD drive can mean only one.
    pub const key: Key = .{ .fields = &.{"system"} };
    pub const parent = "system";

    pub fn check(media: VirtualMedia, scope: Scope) Error!void {
        url_module.check_image(media.image) catch |err| return switch (err) {
            // The message has no part of the URL, which can have a password.
            error.HasLogin => scope.refuse("image", "a URL cannot have a user name or a password, because castor and the BMC show it", .{}),
            error.HasQuery => scope.refuse("image", "a URL cannot have a query or a fragment, because castor and the BMC show it, and it can hold a token", .{}),
            error.InvalidUrl => scope.refuse("image", "\"{s}\" is not the URL of a file with http, https or nfs, such as https://images.example.com/web.iso", .{media.image}),
        };
    }
};
