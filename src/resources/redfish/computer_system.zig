//! `redfish.computer_system`: a host that a BMC controls.
const std = @import("std");
const alondra = @import("alondra");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const RedfishService = @import("service.zig").RedfishService;
const scope_module = @import("../scope.zig");

const Error = alondra.Error;
const Handle = alondra.Handle;
const Key = scope_module.Key;
const Rule = dique.Rule;
const Scope = scope_module.Scope;

pub const ComputerSystem = struct {
    /// What the files, the messages and the commands call the host.
    name: []const u8,
    service: Handle(RedfishService),
    /// castor compares these two with what the BMC says, and changes nothing when one differs.
    serial_number: ?[]const u8 = null,
    uuid: ?[]const u8 = null,

    pub const rules = .{
        .name = Rule{ .text = .{ .characters_max = limits.redfish_name_characters_max } },
        .serial_number = Rule{ .text = .{ .characters_max = limits.redfish_serial_number_characters_max } },
        .uuid = Rule{ .format = .{ .is_valid = is_uuid, .description = "a UUID such as 38947555-7742-3448-3784-823347823834" } },
    };

    /// A command names the host with this alone, so two services cannot have the same name either.
    pub const key: Key = .{ .fields = &.{"name"} };
    pub const parent = "service";

    pub fn check(system: ComputerSystem, scope: Scope) Error!void {
        if (system.serial_number == null and system.uuid == null) return scope.fail("it needs serial_number or uuid, so that castor changes no other host", .{});
        if (system.uuid) |uuid| if (is_not_set(uuid)) return scope.refuse("uuid", "{s} is what a host without a UUID says", .{uuid});
        var systems = scope.resources.all(ComputerSystem);
        while (systems.next()) |other| try system.refuse_same_host(scope, other);
    }

    fn refuse_same_host(system: ComputerSystem, scope: Scope, other: ComputerSystem) Error!void {
        if (is_same(system.uuid, other.uuid)) return scope.refuse("uuid", "the redfish.computer_system {s} has the same one", .{other.name});
        // Two manufacturers can use the same serial number, so castor compares only the hosts of one BMC.
        if (system.service.index == other.service.index and is_same(system.serial_number, other.serial_number)) {
            return scope.refuse("serial_number", "the redfish.computer_system {s} has the same one", .{other.name});
        }
    }
};

fn is_same(one: ?[]const u8, other: ?[]const u8) bool {
    return std.ascii.eqlIgnoreCase(one orelse return false, other orelse return false);
}

/// Whether the text is 32 hexadecimal digits in the groups of RFC 9562, section 4.
fn is_uuid(text: []const u8) bool {
    const form = "00000000-0000-0000-0000-000000000000";
    if (text.len != form.len) return false;
    for (text, form) |byte, wanted| {
        if (if (wanted == '0') !std.ascii.isHex(byte) else byte != wanted) return false;
    }
    return true;
}

/// Whether each digit is 0, or each is F. SMBIOS uses the two for a host without a UUID.
fn is_not_set(uuid: []const u8) bool {
    for ([_][]const u8{ "0-", "fF-" }) |digits| {
        if (std.mem.findNone(u8, uuid, digits) == null) return true;
    }
    return false;
}

test "the UUID of a host" {
    for ([_][]const u8{ "38947555-7742-3448-3784-823347823834", "ABCDEF00-7742-3448-3784-82334782383f" }) |text| try std.testing.expect(is_uuid(text));
    for ([_][]const u8{ "", "38947555774234483784823347823834", "38947555-7742-3448-3784-82334782383", "38947555-7742-3448-3784-82334782383g", "38947555x7742-3448-3784-823347823834" }) |text| try std.testing.expect(!is_uuid(text));
    try std.testing.expect(is_not_set("00000000-0000-0000-0000-000000000000"));
    try std.testing.expect(is_not_set("ffffffff-FFFF-ffff-ffff-ffffffffffff"));
    try std.testing.expect(!is_not_set("00000000-0000-0000-0000-00000000000f"));
}
