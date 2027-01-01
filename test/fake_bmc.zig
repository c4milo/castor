//! A BMC in memory, with one or two hosts. It keeps its state between requests, and each field of `Quirks` makes it behave as
//! some real product does, or makes a request fail.
const std = @import("std");
const redfish = @import("redfish");

const Request = redfish.message.Request;
const Response = redfish.message.Response;

pub const username = "castor";
pub const password = "hunter2";
pub const token = "a-token";
const session_path = "/redfish/v1/SessionService/Sessions/7";

pub const Quirks = struct {
    has_sessions: bool = true,
    /// Each login gets this status.
    login_status: ?u16 = null,
    /// The header `Location` of a login. Without it, the body has the path of the session.
    session_location: ?[]const u8 = "https://192.0.2.10" ++ session_path,
    /// The drives are at the manager, as in older BMCs.
    has_drives_at_manager: bool = false,
    has_drive: bool = true,
    /// The first drive with the type CD is only for an uploaded file, as in Lenovo's XCC.
    has_upload_drive: bool = false,
    /// The manager with the drives controls both hosts.
    has_shared_manager: bool = false,
    /// Without them, the drive takes a PATCH.
    has_media_actions: bool = true,
    needs_protocol: bool = false,
    /// A PATCH without the ETag gives 428.
    needs_etag: bool = false,
    /// A PATCH with an ETag gives 412.
    refuses_etag: bool = false,
    /// The requests for the drive after which it shows a change.
    polls_until_change: u32 = 0,
    /// Says yes to the boot device, and forgets it.
    forgets_boot: bool = false,
    /// Keeps the boot device for each restart, as sushy-tools does.
    always_continuous: bool = false,
    /// The boot device is in the settings of the system.
    has_settings: bool = false,
    /// The virtual CD drive is `UsbCd`, and `Cd` is a real drive.
    is_supermicro: bool = false,
    /// Says yes to the old boot device, and keeps the CD drive.
    ignores_restore: bool = false,
    is_twin: bool = false,
    refuses_boot: bool = false,
    refuses_insert: bool = false,
    refuses_reset: bool = false,
    /// Restarts the host, and closes the connection without an answer.
    loses_reset_answer: bool = false,
    /// Takes each connection and closes it, as a BMC without TLS 1.3 can do in the handshake.
    closes_connections: bool = false,
    /// What the BMC says when it refuses a request, in place of its own words.
    refusal: ?[]const u8 = null,
    root_answer: ?[]const u8 = null,
};

pub const FakeBmc = struct {
    quirks: Quirks = .{},
    power: []const u8 = "On",
    image: ?[]const u8 = null,
    /// What `image` becomes when `polls_until_change` is over.
    next_image: ?[]const u8 = null,
    polls_left: u32 = 0,
    boot_enabled: []const u8 = "Disabled",
    boot_target: []const u8 = "None",
    boot_mode: ?[]const u8 = null,
    resets: std.ArrayList([]const u8) = .empty,
    sessions: u32 = 0,
    waits: u32 = 0,
    /// The method and the path of each request that is no GET.
    writes: std.ArrayList([]const u8) = .empty,
    arena: std.mem.Allocator,

    pub fn client(bmc: *FakeBmc) redfish.message.Client {
        return .{ .context = bmc, .send = send, .wait = wait };
    }

    fn wait(context: *anyopaque, _: u32) !void {
        const bmc: *FakeBmc = @ptrCast(@alignCast(context));
        bmc.waits += 1;
    }

    fn send(context: *anyopaque, request: *const Request) !Response {
        const bmc: *FakeBmc = @ptrCast(@alignCast(context));
        if (request.method != .GET) try bmc.writes.append(bmc.arena, try std.fmt.allocPrint(bmc.arena, "{t} {s}", .{ request.method, request.path }));
        if (std.mem.eql(u8, request.path, "/redfish/v1/")) return bmc.answer_root();
        if (std.mem.eql(u8, request.path, "/redfish/v1/SessionService/Sessions")) return bmc.create_session(request);
        if (!bmc.is_known(request.authentication)) return .{ .status = 401 };
        if (std.mem.eql(u8, request.path, session_path)) {
            bmc.sessions -= 1;
            return .{ .status = 204 };
        }
        return switch (request.method) {
            .GET => bmc.answer_get(request.path),
            .PATCH => bmc.patch(request),
            .POST => bmc.act(request),
            else => .{ .status = 405 },
        };
    }

    fn answer_root(bmc: *FakeBmc) Response {
        if (bmc.quirks.root_answer) |body| return ok(body);
        return ok(if (bmc.quirks.has_sessions)
            \\{"Systems":{"@odata.id":"/redfish/v1/Systems"},"Links":{"Sessions":{"@odata.id":"/redfish/v1/SessionService/Sessions"}}}
        else
            \\{"Systems":{"@odata.id":"/redfish/v1/Systems"}}
        );
    }

    fn create_session(bmc: *FakeBmc, request: *const Request) !Response {
        if (bmc.quirks.login_status) |status| return .{ .status = status, .body = "{\"error\":{\"message\":\"no more sessions\"}}" };
        const login = try std.json.parseFromSliceLeaky(struct { UserName: []const u8, Password: []const u8 }, bmc.arena, request.body, .{});
        if (!is_login(login.UserName, login.Password)) return .{ .status = 401 };
        bmc.sessions += 1;
        return .{ .status = 201, .token = token, .location = bmc.quirks.session_location, .body = "{\"@odata.id\":\"" ++ session_path ++ "\"}" };
    }

    fn is_known(bmc: *const FakeBmc, authentication: redfish.message.Authentication) bool {
        return switch (authentication) {
            .none => false,
            .token => |given| bmc.sessions > 0 and std.mem.eql(u8, given, token),
            .basic => |login| is_login(login.username, login.password),
        };
    }

    fn answer_get(bmc: *FakeBmc, path: []const u8) !Response {
        if (pages.get(path)) |body| return ok(body);
        if (std.mem.eql(u8, path, "/redfish/v1/Systems/1")) return bmc.answer_system();
        if (std.mem.eql(u8, path, "/redfish/v1/Systems/1/Settings")) return ok(try std.fmt.allocPrint(bmc.arena, "{{{s}}}", .{try bmc.boot()}));
        if (std.mem.eql(u8, path, "/redfish/v1/Drives/Cd")) return bmc.answer_drive();
        if (std.mem.eql(u8, path, "/redfish/v1/Systems/2")) return ok(if (bmc.quirks.is_twin)
            \\{"SerialNumber":"EXAMPLE1","UUID":null}
        else
            \\{"SerialNumber":"EXAMPLE2","UUID":null}
        );
        if (std.mem.eql(u8, path, "/redfish/v1/Managers/1")) return ok(if (bmc.quirks.has_shared_manager)
            \\{"VirtualMedia":{"@odata.id":"/redfish/v1/Drives"},"Links":{"ManagerForServers":[{"@odata.id":"/redfish/v1/Systems/1"},{"@odata.id":"/redfish/v1/Systems/2"}]}}
        else
            \\{"VirtualMedia":{"@odata.id":"/redfish/v1/Drives"},"Links":{"ManagerForServers":[{"@odata.id":"/redfish/v1/Systems/1/"}]}}
        );
        return if (std.mem.eql(u8, path, "/redfish/v1/Drives")) bmc.answer_drives() else .{ .status = 404 };
    }

    /// What never changes.
    const pages: std.StaticStringMap([]const u8) = .initComptime(.{
        .{
            "/redfish/v1/Systems",
            \\{"Members":[{"@odata.id":"/redfish/v1/Systems/1"}],"Members@odata.nextLink":"/redfish/v1/Systems?page=2"}
        },
        .{
            "/redfish/v1/Systems?page=2",
            \\{"Members":[{"@odata.id":"/redfish/v1/Systems/2"}]}
        },
        .{
            "/redfish/v1/Drives/RDOC1",
            \\{"MediaTypes":["CD","DVD"],"Image":null,"Inserted":false}
        },
        .{
            "/redfish/v1/Drives/Floppy",
            \\{"MediaTypes":["Floppy","USBStick"],"Image":null,"Inserted":false}
        },
    });

    fn answer_drives(bmc: *const FakeBmc) Response {
        if (!bmc.quirks.has_drive) return ok(
            \\{"Members":[{"@odata.id":"/redfish/v1/Drives/Floppy"}]}
        );
        return ok(if (bmc.quirks.has_upload_drive)
            \\{"Members":[{"@odata.id":"/redfish/v1/Drives/RDOC1"},{"@odata.id":"/redfish/v1/Drives/Cd"}]}
        else
            \\{"Members":[{"@odata.id":"/redfish/v1/Drives/Floppy"},{"@odata.id":"/redfish/v1/Drives/Cd"}]}
        );
    }

    fn answer_system(bmc: *FakeBmc) !Response {
        const place = if (bmc.quirks.has_drives_at_manager)
            \\"Links":{"ManagedBy":[{"@odata.id":"/redfish/v1/Managers/1"}]}
        else
            \\"VirtualMedia":{"@odata.id":"/redfish/v1/Drives"}
        ;
        const settings = if (bmc.quirks.has_settings)
            \\"@Redfish.Settings":{"SettingsObject":{"@odata.id":"/redfish/v1/Systems/1/Settings"}},
        else
            "";
        return ok(try std.fmt.allocPrint(bmc.arena,
            \\{{"SerialNumber":"EXAMPLE1  ","UUID":"38947555-7742-3448-3784-823347823834","Manufacturer":{s},"PowerState":"{s}",{s}{s},{s},
            \\"Actions":{{"#ComputerSystem.Reset":{{"target":"/redfish/v1/Systems/1/Actions/ComputerSystem.Reset","ResetType@Redfish.AllowableValues":["On","GracefulRestart","ForceRestart"]}}}}}}
        , .{ if (bmc.quirks.is_supermicro) "\"Supermicro\"" else "null", bmc.power, settings, place, try bmc.boot() }));
    }

    fn boot(bmc: *FakeBmc) ![]const u8 {
        const mode = if (bmc.boot_mode) |mode| try std.fmt.allocPrint(bmc.arena, ",\"BootSourceOverrideMode\":\"{s}\"", .{mode}) else "";
        return std.fmt.allocPrint(bmc.arena,
            \\"Boot":{{"BootSourceOverrideEnabled":"{s}","BootSourceOverrideTarget":"{s}"{s},"BootSourceOverrideTarget@Redfish.AllowableValues":["Pxe","Cd"{s}]}}
        , .{ bmc.boot_enabled, bmc.boot_target, mode, if (bmc.quirks.is_supermicro) ",\"UsbCd\"" else "" });
    }

    fn answer_drive(bmc: *FakeBmc) !Response {
        if (bmc.polls_left == 0) bmc.image = bmc.next_image else bmc.polls_left -= 1;
        const actions = if (bmc.quirks.has_media_actions)
            \\,"Actions":{"#VirtualMedia.InsertMedia":{"target":"/redfish/v1/Drives/Cd/Insert"},"#VirtualMedia.EjectMedia":{"target":"/redfish/v1/Drives/Cd/Eject"}}
        else
            "";
        const image = if (bmc.image) |image| try std.fmt.allocPrint(bmc.arena, "\"{s}\"", .{image}) else "null";
        return .{ .status = 200, .etag = "\"5\"", .body = try std.fmt.allocPrint(bmc.arena,
            \\{{"MediaTypes":["CD","DVD"],"Image":{s},"Inserted":{}{s}}}
        , .{ image, bmc.image != null, actions }) };
    }

    fn patch(bmc: *FakeBmc, request: *const Request) !Response {
        if (bmc.quirks.needs_etag and request.if_match == null) return .{ .status = 428 };
        if (bmc.quirks.refuses_etag and request.if_match != null) return .{ .status = 412 };
        if (std.mem.eql(u8, request.path, "/redfish/v1/Drives/Cd")) {
            const change = try std.json.parseFromSliceLeaky(struct { Image: ?[]const u8, Inserted: bool }, bmc.arena, request.body, .{ .allocate = .alloc_always });
            return bmc.change_image(change.Image);
        }
        return bmc.patch_boot(request);
    }

    fn patch_boot(bmc: *FakeBmc, request: *const Request) !Response {
        if (bmc.quirks.refusal) |words| return .{ .status = 400, .body = try std.fmt.allocPrint(bmc.arena, "{{\"error\":{{\"message\":\"{s}\"}}}}", .{words}) };
        if (bmc.quirks.refuses_boot) return refuse("Boot is read-only");
        const is_right_place = std.mem.endsWith(u8, request.path, "/Settings") == bmc.quirks.has_settings;
        if (!is_right_place) return refuse("the boot device is in the settings");
        const Boot = struct { BootSourceOverrideEnabled: []const u8, BootSourceOverrideTarget: ?[]const u8 = null, BootSourceOverrideMode: ?[]const u8 = null };
        const change = try std.json.parseFromSliceLeaky(struct { Boot: Boot }, bmc.arena, request.body, .{ .allocate = .alloc_always });
        const is_boot = !std.mem.eql(u8, change.Boot.BootSourceOverrideEnabled, "Disabled");
        if (is_boot and bmc.boot_mode != null and change.Boot.BootSourceOverrideMode == null) return refuse("the mode is missing");
        if (bmc.quirks.forgets_boot or (bmc.quirks.ignores_restore and !is_boot)) return .{ .status = 200 };
        bmc.boot_enabled = if (bmc.quirks.always_continuous) "Continuous" else change.Boot.BootSourceOverrideEnabled;
        bmc.boot_target = change.Boot.BootSourceOverrideTarget orelse "None";
        return .{ .status = 204 };
    }

    fn act(bmc: *FakeBmc, request: *const Request) !Response {
        if (std.mem.eql(u8, request.path, "/redfish/v1/Drives/Cd/Insert")) return bmc.insert(request);
        if (std.mem.eql(u8, request.path, "/redfish/v1/Drives/Cd/Eject")) return if (std.mem.eql(u8, request.body, "{}")) bmc.change_image(null) else refuse("the body is no object");
        if (!std.mem.eql(u8, request.path, "/redfish/v1/Systems/1/Actions/ComputerSystem.Reset")) return .{ .status = 404 };
        const change = try std.json.parseFromSliceLeaky(struct { ResetType: []const u8 }, bmc.arena, request.body, .{ .allocate = .alloc_always });
        if (bmc.quirks.refuses_reset) return refuse("the host is busy");
        try bmc.resets.append(bmc.arena, change.ResetType);
        if (bmc.quirks.loses_reset_answer) return error.ReadFailed;
        return .{ .status = 202 };
    }

    fn insert(bmc: *FakeBmc, request: *const Request) !Response {
        const change = try std.json.parseFromSliceLeaky(struct { Image: []const u8, TransferProtocolType: ?[]const u8 = null }, bmc.arena, request.body, .{ .allocate = .alloc_always });
        if (bmc.quirks.refuses_insert) return .{ .status = 403, .body = "{\"error\":{\"message\":\"no license\"}}" };
        if (bmc.quirks.needs_protocol and !std.mem.eql(u8, change.TransferProtocolType orelse "", "HTTPS")) return refuse("TransferProtocolType is missing");
        if (bmc.next_image != null) return refuse("the drive has an image");
        return bmc.change_image(change.Image);
    }

    fn change_image(bmc: *FakeBmc, image: ?[]const u8) Response {
        bmc.next_image = image;
        bmc.polls_left = bmc.quirks.polls_until_change;
        return .{ .status = 202 };
    }
};

fn ok(body: []const u8) Response {
    return .{ .status = 200, .body = body };
}

fn refuse(comptime text: []const u8) Response {
    return .{ .status = 400, .body = "{\"error\":{\"message\":\"A general error has occurred.\",\"@Message.ExtendedInfo\":[{\"Message\":\"" ++ text ++ "\"}]}}" };
}

fn is_login(given_username: []const u8, given_password: []const u8) bool {
    return std.mem.eql(u8, given_username, username) and std.mem.eql(u8, given_password, password);
}
