//! One login at a BMC, and what this library can do with it.
const std = @import("std");
const message = @import("message.zig");
const schema = @import("schema.zig");

const Allocator = std.mem.Allocator;
const Client = message.Client;
const Request = message.Request;
const Response = message.Response;

const service_root = "/redfish/v1/";
/// The systems, the managers or the drives of one BMC.
const members_max = 256;
const poll_milliseconds = 2_000;
/// A BMC can need most of a minute to open an image over the network. This does not count the time of the requests.
const polls_max = 45;
const boot_polls_max = 5;

/// What tells one host from another.
pub const Identity = struct {
    serial_number: ?[]const u8 = null,
    uuid: ?[]const u8 = null,
};

pub const System = struct {
    path: []const u8,
    values: schema.ComputerSystem,
};

pub const Drive = struct {
    path: []const u8,
    values: schema.VirtualMedia,
};

/// What the BMC said about the request that it refused.
pub const Refusal = struct {
    method: message.Method,
    path: []const u8,
    status: u16,
    /// The words of the BMC, if any. They can have control characters.
    text: ?[]const u8,
};

pub const ResetType = enum { On, GracefulRestart, ForceRestart };

/// How to start a host once from its CD drive.
pub const BootPlan = struct {
    /// The system, or its settings.
    path: []const u8,
    target: []const u8,
    /// What the host has now.
    previous: schema.Boot,
};

pub const ResetPlan = struct {
    path: []const u8,
    kind: ResetType,
};

pub const Error = error{
    /// The BMC does not accept the user name or the password.
    LoginRefused,
    /// The BMC refused a request. `refusal` has its words.
    Refused,
    /// The answer is not what the schema says.
    InvalidAnswer,
    /// The answers do not fit in the memory of the session.
    AnswerTooLong,
    /// No host of the BMC has the identity, or more than one has it.
    NoSuchSystem,
    SeveralSystems,
    /// The host has no virtual CD drive.
    NoDrive,
    /// The manager with the drive controls other hosts too.
    SharedDrive,
    /// The BMC accepted an image, and did not show it in the drive in time.
    ImageNotInserted,
    ImageNotEjected,
    /// The host cannot boot from a CD drive.
    NoCdBoot,
    /// The BMC accepted the boot device, and did not keep it.
    BootNotSet,
    /// The BMC would start from the CD drive at each restart, and not at the next one alone.
    BootNotOnce,
    /// The BMC does not say whether the host is on or off, or the host is between the two.
    UnknownPowerState,
    /// The host has no restart of the kind that it needs.
    NoStart,
    NoGracefulRestart,
    NoForceRestart,
};

pub const Session = struct {
    client: Client,
    credentials: message.Credentials,
    /// Holds what the answers say, until the end of the session.
    arena: Allocator,
    authentication: message.Authentication = .none,
    /// The session at the BMC, which `close` deletes.
    session_path: ?[]const u8 = null,
    systems_path: ?[]const u8 = null,
    /// Set after `error.Refused` and `error.LoginRefused`.
    refusal: ?Refusal = null,
    /// A host that the BMC has, after `error.NoSuchSystem`.
    other_system: ?Identity = null,

    pub fn init(client: Client, credentials: message.Credentials, arena: Allocator) Session {
        return .{ .client = client, .credentials = credentials, .arena = arena };
    }

    /// Logs in. Call `close` afterwards, also when a later step fails.
    pub fn open(session: *Session) !void {
        const root = try session.get(schema.ServiceRoot, service_root);
        session.systems_path = try path_of_link(root.Systems orelse return error.InvalidAnswer);
        const links = root.Links orelse return session.use_basic();
        const sessions = links.Sessions orelse return session.use_basic();
        try session.create_session(try path_of_link(sessions));
    }

    /// Without a session service, each request has the password.
    fn use_basic(session: *Session) void {
        session.authentication = .{ .basic = session.credentials };
    }

    fn create_session(session: *Session, path: []const u8) !void {
        const body = try session.write_body(.{ .UserName = session.credentials.username, .Password = session.credentials.password });
        defer std.crypto.secureZero(u8, body);
        const response = try session.send(.{ .method = .POST, .path = path, .body = body });
        if (response.status == 404 or response.status == 405 or response.status == 501) return session.use_basic();
        session.check(.POST, path, response) catch |err| {
            // Some BMCs give these for a wrong password. A second try would bring the account closer to a lock.
            return if (response.status == 400 or response.status == 403) error.LoginRefused else err;
        };
        session.authentication = .{ .token = try session.copy(response.token orelse return error.InvalidAnswer) };
        session.session_path = try session.path_of_session(response);
    }

    /// The header can be missing, or lead to another service. The body can also have the path.
    fn path_of_session(session: *Session, response: Response) ![]const u8 {
        if (response.location) |location| {
            if (message.path_of(location)) |path| return session.copy(path) else |_| {}
        }
        return path_of_link(try session.parse(schema.Link, response.body));
    }

    /// Logs out. A BMC has few sessions, and keeps an old one for minutes. The result of a run does not depend on this, so an
    /// error has no effect.
    pub fn close(session: *Session) void {
        defer session.authentication = .none;
        const path = session.session_path orelse return;
        session.session_path = null;
        _ = session.send(.{ .method = .DELETE, .path = path }) catch return;
    }

    /// Finds the host that has every given part of the identity.
    pub fn find_system(session: *Session, identity: Identity) !System {
        std.debug.assert(identity.serial_number != null or identity.uuid != null);
        session.other_system = null;
        var found: ?System = null;
        var members = session.members_of(session.systems_path.?);
        while (try members.next()) |path| {
            const system: System = .{ .path = path, .values = try session.get(schema.ComputerSystem, path) };
            if (!has_identity(system.values, identity)) {
                session.other_system = .{ .serial_number = session.without_secrets(system.values.SerialNumber), .uuid = session.without_secrets(system.values.UUID) };
            } else if (found != null) {
                return error.SeveralSystems;
            } else found = system;
        }
        return found orelse error.NoSuchSystem;
    }

    /// Finds the first virtual CD drive of the host. Newer BMCs have the drives at the system, and older ones at its manager.
    pub fn find_drive(session: *Session, system: System) !Drive {
        if (system.values.VirtualMedia) |link| {
            if (try session.find_cd(try path_of_link(link))) |drive| return drive;
        }
        const links = system.values.Links orelse return error.NoDrive;
        for (links.ManagedBy orelse &.{}) |link| {
            const manager = try session.get(schema.Manager, try path_of_link(link));
            const drives = manager.VirtualMedia orelse continue;
            const drive = try session.find_cd(try path_of_link(drives)) orelse continue;
            // Nothing says which host such a drive belongs to.
            return if (try controls_other_system(manager, system)) error.SharedDrive else drive;
        }
        return error.NoDrive;
    }

    fn find_cd(session: *Session, collection: []const u8) !?Drive {
        var members = session.members_of(collection);
        while (try members.next()) |path| {
            const drive: Drive = .{ .path = path, .values = try session.get(schema.VirtualMedia, path) };
            const types = drive.values.MediaTypes orelse continue;
            if ((has_text(types, "CD") or has_text(types, "DVD")) and !is_upload_drive(drive)) return drive;
        }
        return null;
    }

    /// Puts the image into an empty drive, and waits until the BMC shows it there.
    pub fn insert_image(session: *Session, drive: Drive, url: []const u8) !void {
        std.debug.assert(drive.values.inserted_image() == null);
        if (action_of(drive, "#VirtualMedia.InsertMedia")) |action| {
            try session.post_image(try message.path_of(action.target), url);
        } else {
            // Lenovo's XCC has no action.
            try session.patch(drive.path, .{ .Image = url, .Inserted = true });
        }
        _ = try session.wait_for_image(drive.path, url) orelse return error.ImageNotInserted;
    }

    /// Sends the URL alone first, because Supermicro's X11 and X12 refuse the other parameters. Some BMCs need the protocol.
    fn post_image(session: *Session, path: []const u8, url: []const u8) !void {
        session.post(path, .{ .Image = url }) catch |err| {
            if (err != error.Refused or session.refusal.?.status != 400) return err;
            var buffer: [protocol_bytes_max]u8 = undefined;
            const scheme = std.mem.cutScalar(u8, url, ':').?[0];
            try session.post(path, .{ .Image = url, .TransferProtocolType = std.ascii.upperString(&buffer, scheme) });
        };
    }

    /// Empties the drive, and waits until the BMC shows that. Returns the empty drive.
    pub fn eject_image(session: *Session, drive: Drive) !Drive {
        if (action_of(drive, "#VirtualMedia.EjectMedia")) |action| {
            // `.{}` alone would be a JSON array.
            try session.post(try message.path_of(action.target), struct {}{});
        } else try session.patch(drive.path, .{ .Image = null, .Inserted = false });
        return try session.wait_for_image(drive.path, null) orelse error.ImageNotEjected;
    }

    /// Waits until the drive has the image, or none. Null when that takes too long.
    fn wait_for_image(session: *Session, path: []const u8, wanted: ?[]const u8) !?Drive {
        for (0..polls_max) |_| {
            const drive: Drive = .{ .path = path, .values = try session.get(schema.VirtualMedia, path) };
            const image = drive.values.inserted_image();
            if (if (wanted) |url| is_equal(image, url) else image == null) return drive;
            try session.wait();
        }
        return null;
    }

    /// Finds how to start the host from its CD drive. This changes nothing.
    pub fn plan_boot(session: *Session, system: System) !BootPlan {
        const boot = system.values.Boot orelse return error.NoCdBoot;
        const target = cd_target(system.values.Manufacturer orelse "", boot.@"BootSourceOverrideTarget@Redfish.AllowableValues") orelse return error.NoCdBoot;
        return .{ .path = try session.boot_path(system), .target = target, .previous = boot };
    }

    /// Some newer BMCs take the boot device in the settings of the system, which then have `Boot`.
    fn boot_path(session: *Session, system: System) ![]const u8 {
        const settings = system.values.@"@Redfish.Settings" orelse return system.path;
        const path = try path_of_link(settings.SettingsObject orelse return system.path);
        const values = try session.get(schema.ComputerSystem, path);
        return if (values.Boot == null) system.path else path;
    }

    /// Makes the next boot of the host start from its CD drive, and reads the setting again to make sure.
    pub fn boot_from_cd_once(session: *Session, plan: BootPlan) !void {
        try session.patch(plan.path, .{
            .Boot = schema.Boot{
                .BootSourceOverrideEnabled = "Once",
                .BootSourceOverrideTarget = plan.target,
                // Without it, a Supermicro goes back to the BIOS mode.
                .BootSourceOverrideMode = plan.previous.BootSourceOverrideMode,
            },
        });
        for (0..boot_polls_max) |_| {
            const boot = (try session.get(schema.ComputerSystem, plan.path)).Boot orelse return error.BootNotSet;
            if (is_equal(boot.BootSourceOverrideTarget, plan.target)) {
                if (is_equal(boot.BootSourceOverrideEnabled, "Once")) return;
                // An image that installs a system would do so at each restart.
                if (is_equal(boot.BootSourceOverrideEnabled, "Continuous")) return error.BootNotOnce;
            }
            try session.wait();
        }
        return error.BootNotSet;
    }

    /// Restores the boot device that the host had before `boot_from_cd_once`, and reads it again to make sure. Otherwise a later
    /// restart, for another reason, would start from the CD drive.
    pub fn restore_boot(session: *Session, plan: BootPlan) !void {
        const enabled = plan.previous.BootSourceOverrideEnabled orelse "Disabled";
        const is_disabled = std.mem.eql(u8, enabled, "Disabled");
        try session.patch(plan.path, .{ .Boot = if (is_disabled) schema.Boot{ .BootSourceOverrideEnabled = enabled } else schema.Boot{
            .BootSourceOverrideEnabled = enabled,
            .BootSourceOverrideTarget = plan.previous.BootSourceOverrideTarget orelse "None",
            .BootSourceOverrideMode = plan.previous.BootSourceOverrideMode,
        } });
        for (0..boot_polls_max) |_| {
            const boot = (try session.get(schema.ComputerSystem, plan.path)).Boot orelse return error.BootNotSet;
            const is_restored = is_equal(boot.BootSourceOverrideEnabled, enabled) and
                (is_disabled or is_equal(boot.BootSourceOverrideTarget, plan.previous.BootSourceOverrideTarget orelse "None"));
            if (is_restored) return;
            try session.wait();
        }
        return error.BootNotSet;
    }

    /// Finds how to restart the host as it is now. A host that is off can only start. Call it before a change that makes sense
    /// only together with the restart.
    pub fn plan_reset(system: System, is_forced: bool) !ResetPlan {
        const kind = try reset_type(system.values.PowerState, is_forced);
        const refusal = switch (kind) {
            .On => error.NoStart,
            .GracefulRestart => error.NoGracefulRestart,
            .ForceRestart => error.NoForceRestart,
        };
        const actions = system.values.Actions orelse return refusal;
        const action = actions.@"#ComputerSystem.Reset" orelse return refusal;
        if (action.@"ResetType@Redfish.AllowableValues") |allowed| if (!has_text(allowed, @tagName(kind))) return refusal;
        return .{ .path = try message.path_of(action.target), .kind = kind };
    }

    /// After another error than `error.Refused` and `error.LoginRefused`, the BMC can have the request, and restart the host.
    pub fn reset(session: *Session, plan: ResetPlan) !void {
        try session.post(plan.path, .{ .ResetType = @tagName(plan.kind) });
    }

    fn send(session: *Session, request: Request) !Response {
        var authenticated = request;
        authenticated.authentication = session.authentication;
        return session.client.send(session.client.context, &authenticated);
    }

    fn wait(session: *Session) !void {
        try session.client.wait(session.client.context, poll_milliseconds);
    }

    fn get(session: *Session, comptime Type: type, path: []const u8) !Type {
        const response = try session.send(.{ .method = .GET, .path = path });
        try session.check(.GET, path, response);
        return session.parse(Type, response.body);
    }

    fn post(session: *Session, path: []const u8, values: anytype) !void {
        try session.check(.POST, path, try session.send(.{ .method = .POST, .path = path, .body = try session.write_body(values) }));
    }

    /// Some BMCs take a change only with the ETag of the resource, and others refuse each ETag. So the first try has none.
    fn patch(session: *Session, path: []const u8, values: anytype) !void {
        var request: Request = .{ .method = .PATCH, .path = path, .body = try session.write_body(values) };
        const first = try session.send(request);
        // RFC 9110, section 13.1.1, and RFC 6585, section 3.
        if (first.status != 412 and first.status != 428) return session.check(.PATCH, path, first);
        const current = try session.send(.{ .method = .GET, .path = path });
        try session.check(.GET, path, current);
        request.if_match = try session.copy(current.etag orelse "*");
        try session.check(.PATCH, path, try session.send(request));
    }

    fn check(session: *Session, method: message.Method, path: []const u8, response: Response) !void {
        if (response.is_success()) return;
        const answer = session.parse(schema.ErrorAnswer, response.body) catch schema.ErrorAnswer{};
        session.refusal = .{ .method = method, .path = session.without_secrets(path) orelse "a path", .status = response.status, .text = session.without_secrets(answer.text()) };
        return if (response.status == 401) error.LoginRefused else error.Refused;
    }

    /// Null for a text with the password or the token. A BMC can repeat a part of a request in what it says, and other people can
    /// read the output of a program.
    pub fn without_secrets(session: *const Session, text: ?[]const u8) ?[]const u8 {
        const shown = text orelse return null;
        if (std.mem.find(u8, shown, session.credentials.password) != null) return null;
        if (session.authentication == .token and std.mem.find(u8, shown, session.authentication.token) != null) return null;
        return shown;
    }

    fn parse(session: *Session, comptime Type: type, body: []const u8) error{ InvalidAnswer, AnswerTooLong }!Type {
        return std.json.parseFromSliceLeaky(Type, session.arena, body, .{
            .ignore_unknown_fields = true,
            .duplicate_field_behavior = .use_last,
            .allocate = .alloc_always,
        }) catch |err| return if (err == error.OutOfMemory) error.AnswerTooLong else error.InvalidAnswer;
    }

    fn write_body(session: *Session, values: anytype) error{AnswerTooLong}![]u8 {
        return std.json.Stringify.valueAlloc(session.arena, values, .{ .emit_null_optional_fields = false }) catch return error.AnswerTooLong;
    }

    fn copy(session: *Session, text: []const u8) error{AnswerTooLong}![]const u8 {
        return session.arena.dupe(u8, text) catch return error.AnswerTooLong;
    }

    fn members_of(session: *Session, collection: []const u8) Members {
        return .{ .session = session, .page_path = collection };
    }

    /// The paths of the members of a collection, which can have several pages.
    const Members = struct {
        session: *Session,
        page_path: ?[]const u8,
        links: []const schema.Link = &.{},
        index: usize = 0,
        count: usize = 0,

        fn next(members: *Members) !?[]const u8 {
            while (members.index == members.links.len) {
                const page = try members.session.get(schema.Collection, members.page_path orelse return null);
                members.links = page.Members orelse &.{};
                members.index = 0;
                // An empty page with a next one would have no end.
                const next_page = if (members.links.len == 0) null else page.@"Members@odata.nextLink";
                members.page_path = if (next_page) |link| try message.path_of(link) else null;
            }
            if (members.count == members_max) return error.AnswerTooLong;
            defer members.index += 1;
            members.count += 1;
            return try path_of_link(members.links[members.index]);
        }
    };
};

/// The longest scheme of a URL that `post_image` writes in upper case.
const protocol_bytes_max = 16;

fn path_of_link(link: schema.Link) error{InvalidAnswer}![]const u8 {
    return message.path_of(link.@"@odata.id");
}

/// A drive for a file that a person uploads to Lenovo's XCC. It takes no URL, and says so only in the documents:
/// https://pubs.lenovo.com/xcc3-restapi/insert_eject_virtual_media_patch
fn is_upload_drive(drive: Drive) bool {
    if (action_of(drive, "#VirtualMedia.InsertMedia") != null) return false;
    const name = drive.path[std.mem.findScalarLast(u8, drive.path, '/').? + 1 ..];
    return std.mem.startsWith(u8, name, "Remote") or std.mem.startsWith(u8, name, "RDOC");
}

fn controls_other_system(manager: schema.Manager, system: System) error{InvalidAnswer}!bool {
    const links = manager.Links orelse return false;
    for (links.ManagerForServers orelse &.{}) |link| {
        if (!std.mem.eql(u8, std.mem.trimEnd(u8, try path_of_link(link), "/"), std.mem.trimEnd(u8, system.path, "/"))) return true;
    }
    return false;
}

fn reset_type(power_state: ?[]const u8, is_forced: bool) error{UnknownPowerState}!ResetType {
    if (is_equal(power_state, "Off")) return .On;
    if (!is_equal(power_state, "On")) return error.UnknownPowerState;
    return if (is_forced) .ForceRestart else .GracefulRestart;
}

fn action_of(drive: Drive, comptime name: []const u8) ?schema.VirtualMedia.Action {
    return @field(drive.values.Actions orelse return null, name);
}

fn has_identity(system: schema.ComputerSystem, identity: Identity) bool {
    return matches_identity(system.SerialNumber, identity.serial_number) and matches_identity(system.UUID, identity.uuid);
}

/// Whether the BMC has the wanted text, or no text is wanted. Some BMCs fill a serial number with spaces.
fn matches_identity(actual: ?[]const u8, wanted: ?[]const u8) bool {
    const text = wanted orelse return true;
    return std.ascii.eqlIgnoreCase(std.mem.trim(u8, actual orelse return false, " "), text);
}

/// The name of the virtual CD drive among the boot devices. On a Supermicro it is a drive at USB, and `Cd` is a real one.
fn cd_target(manufacturer: []const u8, allowed: ?[]const []const u8) ?[]const u8 {
    const targets = allowed orelse return "Cd";
    const has_usb = has_text(targets, "UsbCd");
    if (has_usb and std.ascii.findIgnoreCase(manufacturer, "supermicro") != null) return "UsbCd";
    if (has_text(targets, "Cd")) return "Cd";
    return if (has_usb) "UsbCd" else null;
}

fn has_text(texts: []const []const u8, wanted: []const u8) bool {
    for (texts) |text| if (std.mem.eql(u8, text, wanted)) return true;
    return false;
}

fn is_equal(actual: ?[]const u8, wanted: []const u8) bool {
    return std.mem.eql(u8, actual orelse return false, wanted);
}

test "the boot device of a virtual CD drive" {
    try std.testing.expectEqualStrings("Cd", cd_target("", null).?);
    try std.testing.expectEqualStrings("Cd", cd_target("Dell Inc.", &.{ "Pxe", "UsbCd", "Cd" }).?);
    try std.testing.expectEqualStrings("UsbCd", cd_target("Supermicro", &.{ "Pxe", "UsbCd", "Cd" }).?);
    try std.testing.expectEqualStrings("Cd", cd_target("Supermicro", &.{ "Pxe", "Cd" }).?);
    try std.testing.expectEqualStrings("UsbCd", cd_target("", &.{"UsbCd"}).?);
    try std.testing.expect(cd_target("", &.{"Pxe"}) == null);
}
