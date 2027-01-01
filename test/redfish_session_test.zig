//! Each step of a session against a BMC in memory, with the behaviour of several products.
const std = @import("std");
const redfish = @import("redfish");
const fake_bmc = @import("fake_bmc.zig");

const FakeBmc = fake_bmc.FakeBmc;
const Quirks = fake_bmc.Quirks;
const Session = redfish.Session;
const testing = std.testing;

const url = "https://images.example.com/web-1.iso";
const other_url = "https://images.example.com/other.iso";
const right_host: redfish.session.Identity = .{ .serial_number = "EXAMPLE1" };

comptime {
    // `-Dtest-filter` can leave out every test, and the module must then still link the C code of colibri.
    _ = redfish;
}

/// A BMC, and a session that is open.
const Fixture = struct {
    arena: std.heap.ArenaAllocator,
    bmc: FakeBmc,
    session: Session,

    fn init(fixture: *Fixture, quirks: Quirks) !void {
        fixture.init_closed(quirks, fake_bmc.password);
        errdefer fixture.arena.deinit();
        try fixture.session.open();
    }

    fn init_closed(fixture: *Fixture, quirks: Quirks, password: []const u8) void {
        fixture.arena = .init(testing.allocator);
        fixture.bmc = .{ .quirks = quirks, .arena = fixture.arena.allocator() };
        fixture.session = .init(fixture.bmc.client(), .{ .username = fake_bmc.username, .password = password }, fixture.arena.allocator());
    }

    fn deinit(fixture: *Fixture) void {
        fixture.session.close();
        fixture.arena.deinit();
    }
};

test "a session logs in and out" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.arena.deinit();
    try testing.expectEqual(1, fixture.bmc.sessions);
    fixture.session.close();
    fixture.session.close();
    try testing.expectEqual(0, fixture.bmc.sessions);
    try testing.expectEqualDeep(&[_][]const u8{ "POST /redfish/v1/SessionService/Sessions", "DELETE /redfish/v1/SessionService/Sessions/7" }, fixture.bmc.writes.items);
}

test "a wrong password is tried once" {
    var fixture: Fixture = undefined;
    fixture.init_closed(.{}, "wrong");
    defer fixture.deinit();
    try testing.expectError(error.LoginRefused, fixture.session.open());
    try testing.expectEqual(1, fixture.bmc.writes.items.len);
}

test "a BMC without sessions gets the password with each request" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .has_sessions = false });
    defer fixture.deinit();
    _ = try fixture.session.find_system(right_host);
    try testing.expectEqual(0, fixture.bmc.writes.items.len);
}

test "a login service that does not exist, and one that refuses each login" {
    for ([_]u16{ 404, 405, 501 }) |status| {
        var fixture: Fixture = undefined;
        try fixture.init(.{ .login_status = status });
        defer fixture.deinit();
        _ = try fixture.session.find_system(right_host);
        try testing.expectEqual(1, fixture.bmc.writes.items.len);
    }
    for ([_]u16{ 400, 403 }) |status| {
        var fixture: Fixture = undefined;
        fixture.init_closed(.{ .login_status = status }, fake_bmc.password);
        defer fixture.deinit();
        try testing.expectError(error.LoginRefused, fixture.session.open());
        try testing.expectEqualStrings("no more sessions", fixture.session.refusal.?.text.?);
    }
}

test "the path of a session in the body of the answer" {
    for ([_]?[]const u8{ null, "/other/Sessions/7", "http://192.0.2.10" }) |location| {
        var fixture: Fixture = undefined;
        try fixture.init(.{ .session_location = location });
        defer fixture.arena.deinit();
        fixture.session.close();
        try testing.expectEqual(0, fixture.bmc.sessions);
    }
}

test "an answer that is no service root, or that leads to another host" {
    for ([_][]const u8{
        "",
        "<html>",
        "{}",
        "[]",
        \\{"Systems":{"@odata.id":"/redfish/v1/Systems"},"Links":{"Sessions":{"@odata.id":"/login"}}}
        ,
        \\{"Systems":{"@odata.id":"https://192.0.2.99/a"},"Links":{"Sessions":{"@odata.id":"/redfish/v1/SessionService/Sessions"}}}
    }) |answer| {
        var fixture: Fixture = undefined;
        fixture.init_closed(.{ .root_answer = answer }, fake_bmc.password);
        defer fixture.deinit();
        try testing.expectError(error.InvalidAnswer, fixture.session.open());
        try testing.expectEqual(0, fixture.bmc.writes.items.len);
    }
}

test "the identity of a host on two pages" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    const uuid = "38947555-7742-3448-3784-823347823834";
    try testing.expectEqualStrings("/redfish/v1/Systems/1", (try fixture.session.find_system(.{ .serial_number = "example1", .uuid = uuid })).path);
    try testing.expectEqualStrings("/redfish/v1/Systems/2", (try fixture.session.find_system(.{ .serial_number = "EXAMPLE2" })).path);
    // The BMC gives no UUID for the second host.
    try testing.expectError(error.NoSuchSystem, fixture.session.find_system(.{ .serial_number = "EXAMPLE2", .uuid = uuid }));
    try testing.expectError(error.NoSuchSystem, fixture.session.find_system(.{ .serial_number = "EXAMPLE3" }));
    try testing.expectEqualStrings("EXAMPLE2", fixture.session.other_system.?.serial_number.?);
    fixture.bmc.quirks.is_twin = true;
    try testing.expectError(error.SeveralSystems, fixture.session.find_system(right_host));
}

test "an image goes into the drive and out of it" {
    for ([_]Quirks{
        .{},
        .{ .has_drives_at_manager = true },
        .{ .has_upload_drive = true },
        .{ .has_media_actions = false },
        .{ .has_media_actions = false, .needs_etag = true },
        .{ .has_media_actions = false, .refuses_etag = true },
        .{ .needs_protocol = true },
        .{ .polls_until_change = 3 },
    }) |quirks| {
        var fixture: Fixture = undefined;
        try fixture.init(quirks);
        defer fixture.deinit();
        const system = try fixture.session.find_system(right_host);
        const empty = try fixture.session.find_drive(system);
        try testing.expect(empty.values.inserted_image() == null);
        try fixture.session.insert_image(empty, url);
        try testing.expectEqualStrings(url, fixture.bmc.image.?);
        const full = try fixture.session.find_drive(system);
        try testing.expectEqualStrings(url, full.values.inserted_image().?);
        const ejected = try fixture.session.eject_image(full);
        try testing.expect(ejected.values.inserted_image() == null);
        try testing.expect(fixture.bmc.image == null);
        try testing.expectEqual(2 * quirks.polls_until_change, fixture.bmc.waits);
    }
}

test "a drive that never shows the change, and a host without a drive" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .polls_until_change = 1000 });
    defer fixture.deinit();
    const system = try fixture.session.find_system(right_host);
    try testing.expectError(error.ImageNotInserted, fixture.session.insert_image(try fixture.session.find_drive(system), url));
    fixture.bmc.image = other_url;
    try testing.expectError(error.ImageNotEjected, fixture.session.eject_image(try fixture.session.find_drive(system)));
    fixture.bmc.quirks.has_drive = false;
    try testing.expectError(error.NoDrive, fixture.session.find_drive(system));
}

test "a drive of a manager that controls two hosts" {
    var fixture: Fixture = undefined;
    try fixture.init(.{ .has_drives_at_manager = true, .has_shared_manager = true });
    defer fixture.deinit();
    try testing.expectError(error.SharedDrive, fixture.session.find_drive(try fixture.session.find_system(right_host)));
}

test "the next boot starts from the CD drive" {
    for ([_]Quirks{ .{}, .{ .has_settings = true }, .{ .needs_etag = true }, .{ .is_supermicro = true } }) |quirks| {
        for ([_]?[]const u8{ null, "UEFI" }) |mode| {
            var fixture: Fixture = undefined;
            try fixture.init(quirks);
            defer fixture.deinit();
            fixture.bmc.boot_mode = mode;
            fixture.bmc.boot_enabled = "Continuous";
            fixture.bmc.boot_target = "Pxe";
            const plan = try fixture.session.plan_boot(try fixture.session.find_system(right_host));
            try fixture.session.boot_from_cd_once(plan);
            try testing.expectEqualStrings("Once", fixture.bmc.boot_enabled);
            try testing.expectEqualStrings(if (quirks.is_supermicro) "UsbCd" else "Cd", fixture.bmc.boot_target);
            try fixture.session.restore_boot(plan);
            try testing.expectEqualStrings("Continuous", fixture.bmc.boot_enabled);
            try testing.expectEqualStrings("Pxe", fixture.bmc.boot_target);
        }
    }
    var fixture: Fixture = undefined;
    try fixture.init(.{ .forgets_boot = true });
    defer fixture.deinit();
    const plan = try fixture.session.plan_boot(try fixture.session.find_system(right_host));
    try testing.expectError(error.BootNotSet, fixture.session.boot_from_cd_once(plan));
    fixture.bmc.quirks = .{ .always_continuous = true };
    try testing.expectError(error.BootNotOnce, fixture.session.boot_from_cd_once(plan));
    fixture.bmc.quirks = .{ .ignores_restore = true };
    try fixture.session.boot_from_cd_once(plan);
    try testing.expectError(error.BootNotSet, fixture.session.restore_boot(plan));
}

test "a restart fits the power state, and castor forces none by itself" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    const running = try fixture.session.find_system(right_host);
    try testing.expectEqual(.GracefulRestart, (try Session.plan_reset(running, false)).kind);
    try testing.expectEqual(.ForceRestart, (try Session.plan_reset(running, true)).kind);
    var limited = running;
    const reset = &limited.values.Actions.?.@"#ComputerSystem.Reset".?;
    reset.@"ResetType@Redfish.AllowableValues" = &.{"GracefulRestart"};
    try testing.expectError(error.NoForceRestart, Session.plan_reset(limited, true));
    reset.@"ResetType@Redfish.AllowableValues" = &.{"ForceRestart"};
    try testing.expectError(error.NoGracefulRestart, Session.plan_reset(limited, false));
    limited.values.PowerState = "Off";
    try testing.expectError(error.NoStart, Session.plan_reset(limited, false));
    limited.values.PowerState = "PoweringOn";
    try testing.expectError(error.UnknownPowerState, Session.plan_reset(limited, false));
    fixture.bmc.power = "Off";
    try fixture.session.reset(try Session.plan_reset(try fixture.session.find_system(right_host), true));
    try testing.expectEqualDeep(&[_][]const u8{"On"}, fixture.bmc.resets.items);
}

test "a refusal keeps the words of the BMC, and never the password or the token" {
    var fixture: Fixture = undefined;
    try fixture.init(.{});
    defer fixture.deinit();
    const plan = try fixture.session.plan_boot(try fixture.session.find_system(right_host));
    fixture.bmc.quirks.has_settings = true;
    try testing.expectError(error.Refused, fixture.session.boot_from_cd_once(plan));
    const refusal = fixture.session.refusal.?;
    try testing.expectEqualStrings("the boot device is in the settings", refusal.text.?);
    try testing.expectEqual(400, refusal.status);
    try testing.expectEqualStrings("/redfish/v1/Systems/1", refusal.path);
    for ([_][]const u8{ "unknown value " ++ fake_bmc.password, "unknown value " ++ fake_bmc.token }) |words| {
        fixture.bmc.quirks.refusal = words;
        try testing.expectError(error.Refused, fixture.session.boot_from_cd_once(plan));
        try testing.expect(fixture.session.refusal.?.text == null);
    }
}
