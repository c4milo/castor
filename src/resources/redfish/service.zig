//! `redfish.service`: the Redfish service of a BMC, and how castor logs in to it.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const path = @import("../../path.zig");
const scope_module = @import("../scope.zig");
const Secret = @import("../../builtin/encrypted_secret.zig").Secret;
const url_module = @import("url.zig");

const Error = alondra.Error;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

pub const RedfishService = struct {
    /// What the files and the messages call the BMC. The BMC does not know it.
    name: []const u8,
    /// The URL without a path, such as `https://192.0.2.10`.
    url: []const u8,
    username: []const u8,
    password: alondra.Handle(Secret),
    /// The path of a PEM file with the certificate of the BMC, or of the authority that signed it. It starts at the folder of
    /// the first Starlark file. Without it, castor trusts the authorities of the computer.
    /// It has no effect until castor has HTTPS.
    certificate: ?[]const u8 = null,
    /// Lets this BMC use a TLS 1.3 key exchange that a quantum computer could break. It has no effect until castor has HTTPS.
    allow_classical_key_exchange: bool = false,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.redfish_name_characters_max } },
        .url = Rule.custom,
        .username = Rule{ .text = .{ .characters_max = limits.redfish_username_characters_max } },
        .certificate = Rule{ .text = .{ .characters_max = limits.secret_path_characters_max } },
    };

    pub const key: Key = .{ .fields = &.{"name"} };

    pub fn check(service: RedfishService, scope: Scope) Error!void {
        const address = try check_url(scope, service.url);
        // RFC 7617, section 2: the first colon ends the user name.
        if (std.mem.findScalar(u8, service.username, ':') != null) return scope.refuse("username", "a user name cannot have a colon, because HTTP ends it there", .{});
        if (service.certificate) |file| {
            if (!path.is_relative(file)) return scope.refuse("certificate", "\"{s}\" is not a path that goes down from the folder of the file, such as certificates/bmc.pem", .{file});
        }
        if (address.scheme == .http) try check_plain(service, scope);
        var services = scope.resources.all(RedfishService);
        while (services.next()) |other| {
            const other_address = url_module.parse_service(other.url) catch unreachable; // The check of the other one passed.
            if (address.is_same(other_address)) return scope.refuse("url", "the redfish.service {s} has the same one", .{other.name});
        }
    }

    /// Refuses the arguments that say how TLS must work, when the URL has none.
    fn check_plain(service: RedfishService, scope: Scope) Error!void {
        const reason = "an http URL has no TLS, so remove it";
        if (service.certificate != null) return scope.refuse("certificate", reason, .{});
        if (service.allow_classical_key_exchange) return scope.refuse("allow_classical_key_exchange", reason, .{});
    }
};

fn check_url(scope: Scope, text: []const u8) Error!url_module.Address {
    return url_module.parse_service(text) catch |err| switch (err) {
        // The message has no part of the URL, which can have a password.
        error.HasLogin => scope.refuse("url", "a URL cannot have a user name or a password. Use username and password", .{}),
        error.NotEncrypted => scope.refuse("url", "{s} has no TLS, and castor takes http only for a program on this computer. Use https", .{text}),
        error.HasPath => scope.refuse("url", "it can have only a host and a port, such as https://192.0.2.10. castor adds the path", .{}),
        error.InvalidUrl => scope.refuse("url", "\"{s}\" is not the URL of a BMC, such as https://192.0.2.10", .{text}),
    };
}
