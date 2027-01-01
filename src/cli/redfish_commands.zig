//! What the commands do with the hosts of the files: compare and change the ISO images in their drives, and boot them.
const std = @import("std");
const bmc_trust = @import("bmc_trust.zig");
const castor = @import("castor");
const command_line = @import("command_line.zig");
const redfish = @import("redfish");
const io_module = @import("io");
const RedfishClient = io_module.RedfishClient;
const Reporter = @import("reporter.zig").Reporter;
const SecretValues = @import("secret_values.zig").SecretValues;
const stdx = @import("stdx");

const Allocator = std.mem.Allocator;
const ComputerSystem = castor.ResourceType("redfish.computer_system");
const OldImage = castor.OldImage;
const RedfishService = castor.ResourceType("redfish.service");
const Session = redfish.Session;
const VirtualMedia = castor.ResourceType("redfish.virtual_media");
const VisibleText = castor.VisibleText;

/// What castor read about one resource.
const Reading = union(enum) {
    not_read,
    /// A BMC that accepts the login, or a host that it has.
    found,
    /// The drive has the image of the file.
    same_image,
    /// The drive is empty, or has another image.
    other_image: OldImage,
};

/// What castor needs before it connects to a BMC.
const Access = struct {
    service: RedfishService,
    password: []const u8,
    /// Empty for a BMC without TLS.
    pins: []const io_module.http_client.Pin,
};

/// The connection to the BMC of a service. It must not move after `init`.
const Login = struct {
    service: RedfishService,
    client: RedfishClient,
    session: Session,
    fixed: std.heap.FixedBufferAllocator,
    /// The end of the message about a step that failed: what castor had already changed at the host.
    after_failure: [2][]const u8 = .{ "", "" },
    /// The other host of the file, after `error.SameHost`.
    same_host: []const u8 = "",

    fn init(login: *Login, reporter: Reporter, access: Access, crypto: *const stdx.crypto.Context) !void {
        const gpa = reporter.gpa;
        const memory = try gpa.alloc(u8, castor.limits.redfish_session_bytes);
        errdefer gpa.free(memory);
        const service = access.service;
        login.* = .{ .service = service, .client = undefined, .session = undefined, .fixed = .init(memory) };
        try login.client.init(gpa, reporter.io, .{ .url = service.url, .pins = access.pins, .allow_classical_key_exchange = service.allow_classical_key_exchange }, crypto.*);
        login.session = .init(login.client.interface(), .{ .username = service.username, .password = access.password }, login.fixed.allocator());
    }

    /// Logs out, and forgets the token and what the BMC said. `SecretValues` keeps the password.
    fn deinit(login: *Login, reporter: Reporter) void {
        login.session.close();
        login.client.deinit(reporter.gpa);
        std.crypto.secureZero(u8, login.fixed.buffer[0..login.fixed.end_index]);
        reporter.gpa.free(login.fixed.buffer);
    }

    fn has_tls(login: *const Login) bool {
        return login.client.http.server.trust != null;
    }

    /// The words of the first failure stay, because they say what went wrong.
    fn restore_boot(login: *Login, plan: redfish.session.BootPlan) void {
        const refusal = login.session.refusal;
        defer login.session.refusal = refusal;
        login.after_failure[1] = if (login.session.restore_boot(plan)) ". castor restored the old boot device" else |_| ". The next restart of the host can start from the image, because castor could not restore the old boot device. Before anybody restarts the host, turn off the one-time boot in the web interface of the BMC";
    }

    /// The image that castor can show. A URL that castor did not write can have a login or a token.
    fn shown_image(login: *const Login, arena: Allocator, url: ?[]const u8) !OldImage {
        const image = url orelse return .none;
        if (has_secret_place(image) or login.session.without_secrets(image) == null) return .hidden;
        // The memory of the session ends before the output.
        return .{ .url = try arena.dupe(u8, image) };
    }
};

pub const RedfishCommands = struct {
    configuration: *const castor.Configuration,
    secrets: SecretValues,
    trust: bmc_trust.BmcTrust,
    reporter: Reporter,
    arena: Allocator,

    /// Fills the states of the resources of Redfish. Returns false after it has printed what is wrong.
    pub fn compare(commands: *RedfishCommands, comparison: *castor.Comparison) !bool {
        const readings = try commands.read_all() orelse return false;
        for (readings, comparison.states.items) |reading, *state| {
            switch (reading) {
                .not_read => continue,
                .found, .same_image => state.* = .{ .found = .{ .id = null, .differences = &.{} } },
                .other_image => |image| {
                    const actual = switch (image) {
                        .none => {
                            state.* = .missing;
                            continue;
                        },
                        .hidden => castor.hidden_image,
                        .url => |url| url,
                    };
                    const differences = comparison.new_differences();
                    differences.add("image", .{ .text = actual }, .in_place) catch return commands.reporter.refuse_command("the answers are larger than castor's limits");
                    state.* = .{ .found = .{ .id = null, .differences = differences.all() } };
                },
            }
        }
        return true;
    }

    /// Puts the declared image into the drive of each host. It changes nothing when one BMC or one host is wrong.
    pub fn apply(commands: *RedfishCommands) !bool {
        if (try commands.refuse_data_sources() or try commands.refuse_other_types()) return false;
        const readings = try commands.read_all() orelse return false;
        const output: castor.ImageChangeShow = .{
            .configuration = commands.configuration,
            .writer = commands.reporter.output.writer,
            .json = commands.reporter.json,
        };
        var changed: usize = 0;
        var same: usize = 0;
        for (readings, 0..) |reading, index| switch (reading) {
            .not_read, .found => {},
            .same_image => same += 1,
            .other_image => |image| {
                if (!try commands.change_image(index, changed)) return false;
                try output.show(index, image);
                // The next host can take a minute.
                try output.writer.flush();
                changed += 1;
            },
        };
        try output.end(changed, same);
        return true;
    }

    /// castor must not look as if it applied a resource that it cannot change.
    fn refuse_other_types(commands: *const RedfishCommands) !bool {
        for (commands.configuration.resources.entries.items) |entry| switch (entry.resource) {
            inline else => |declared, tag| if (comptime castor.provider_of(@TypeOf(declared)) != .redfish) {
                _ = try commands.reporter.refuse_command("castor cannot change " ++ @tagName(tag) ++ " yet. Put the resources of Redfish into a file of their own, or give --dry-run to compare all of them");
                return true;
            },
        };
        return false;
    }

    /// Without an answer of AWS, a data source has no values, and a file can declare something else with them.
    fn refuse_data_sources(commands: *const RedfishCommands) !bool {
        if (commands.configuration.resources.providers.aws.data_sources.items.len == 0) return false;
        _ = try commands.reporter.refuse_command("the file reads resources of AWS, and only castor apply --dry-run can do that yet. Put the resources of Redfish into a file of their own");
        return true;
    }

    /// Runs the action for one host.
    pub fn run(commands: *RedfishCommands, options: command_line.Run) !bool {
        if (try commands.refuse_data_sources()) return false;
        const media = commands.find_media(options.host) orelse {
            const reason = try std.fmt.allocPrint(commands.arena, "the file declares no redfish.virtual_media for a host with the name {f}", .{VisibleText{ .text = options.host }});
            return commands.reporter.refuse_command(reason);
        };
        const host = commands.configuration.resources.get(media.system);
        const service = commands.configuration.resources.get(host.service);
        const access = try commands.access_to(service) orelse return false;
        try commands.show_exception(&commands.configuration.resources.entries.items[host.service.index]);
        var login: Login = undefined;
        try login.init(commands.reporter, access, commands.secrets.crypto);
        defer login.deinit(commands.reporter);
        const reset = switch (options.action) {
            .boot_iso => boot_iso(&login, host, media, options.is_forced),
        } catch |err| return commands.refuse_step(&login, host, err);
        try castor.show_boot(commands.reporter.output.writer, commands.reporter.json != null, host.name, media.image, @tagName(reset.kind));
        return true;
    }

    /// The output must say it when a BMC may use a key exchange that is not post-quantum.
    fn show_exception(commands: *const RedfishCommands, entry: anytype) !void {
        const service = entry.as(RedfishService) orelse return;
        if (!service.allow_classical_key_exchange) return;
        const writer = commands.reporter.output.writer;
        try castor.show_classical_key_exchange(writer, commands.reporter.json, service, &entry.trace);
        // A person must see it before castor sends the password.
        try writer.flush();
    }

    fn find_media(commands: *const RedfishCommands, host: []const u8) ?VirtualMedia {
        for (commands.configuration.resources.entries.items) |*entry| {
            const media = entry.as(VirtualMedia) orelse continue;
            if (std.mem.eql(u8, commands.configuration.resources.get(media.system).name, host)) return media;
        }
        return null;
    }

    /// Reads every BMC, also after one has failed, so that a person sees all that is wrong. Returns null when one has failed.
    fn read_all(commands: *RedfishCommands) !?[]const Reading {
        const entries = commands.configuration.resources.entries.items;
        const readings = try commands.arena.alloc(Reading, entries.len);
        @memset(readings, .not_read);
        // A wrong key or a wrong certificate file must stop castor before the first request.
        for (entries) |*entry| {
            _ = try commands.access_to(entry.as(RedfishService) orelse continue) orelse return null;
        }
        for (entries) |*entry| try commands.show_exception(entry);
        var is_right = true;
        for (entries, 0..) |*entry, index| {
            const service = entry.as(RedfishService) orelse continue;
            if (!try commands.read_service(service, @intCast(index), readings)) is_right = false;
        }
        return if (is_right) readings else null;
    }

    fn read_service(commands: *RedfishCommands, service: RedfishService, index: u32, readings: []Reading) !bool {
        const access = try commands.access_to(service) orelse return false;
        var login: Login = undefined;
        try login.init(commands.reporter, access, commands.secrets.crypto);
        defer login.deinit(commands.reporter);
        login.session.open() catch |err| return commands.refuse_step(&login, null, err);
        readings[index] = .found;
        var names: Names = .empty;
        var is_right = true;
        for (commands.configuration.resources.entries.items, 0..) |*entry, position| {
            const host = entry.as(ComputerSystem) orelse continue;
            if (host.service.index != index) continue;
            commands.read_host(&login, &names, host, @intCast(position), readings) catch |err| {
                is_right = try commands.refuse_step(&login, host, err);
                // Without a session, each request has the password. A BMC can lock the account after a few wrong ones.
                if (err == error.LoginRefused) break;
            };
        }
        return is_right;
    }

    /// The names of the hosts of one BMC, by the paths of their systems and drives.
    const Names = std.StringArrayHashMapUnmanaged([]const u8);

    fn read_host(commands: *RedfishCommands, login: *Login, names: *Names, host: ComputerSystem, index: u32, readings: []Reading) !void {
        const system = try login.session.find_system(identity_of(host));
        const same = try names.getOrPutValue(commands.arena, try commands.arena.dupe(u8, system.path), host.name);
        login.same_host = same.value_ptr.*;
        // One can have the serial number, and the other one the UUID, so the check of the file cannot see it.
        if (!std.mem.eql(u8, login.same_host, host.name)) return error.SameHost;
        readings[index] = .found;
        for (commands.configuration.resources.entries.items, readings) |*entry, *reading| {
            const media = entry.as(VirtualMedia) orelse continue;
            if (media.system.index != index) continue;
            const drive = try login.session.find_drive(system);
            if ((try names.getOrPut(commands.arena, try commands.arena.dupe(u8, drive.path))).found_existing) return error.SharedDrive;
            const image = drive.values.inserted_image();
            reading.* = if (is_image(image, media.image)) .same_image else .{ .other_image = try login.shown_image(commands.arena, image) };
        }
    }

    /// `changed` counts the hosts that castor changed before this one.
    fn change_image(commands: *RedfishCommands, index: usize, changed: usize) !bool {
        const media = commands.configuration.resources.entries.items[index].as(VirtualMedia).?;
        const host = commands.configuration.resources.get(media.system);
        const service = commands.configuration.resources.get(host.service);
        const access = try commands.access_to(service) orelse return false;
        var login: Login = undefined;
        try login.init(commands.reporter, access, commands.secrets.crypto);
        defer login.deinit(commands.reporter);
        login.after_failure[1] = try std.fmt.allocPrint(commands.arena, ". Before this host, castor changed {d}. Run castor apply again to continue", .{changed});
        insert(&login, host, media) catch |err| return commands.refuse_step(&login, host, err);
        return true;
    }

    /// Returns null after it has printed what is missing.
    fn access_to(commands: *RedfishCommands, service: RedfishService) !?Access {
        const pins = commands.trust.pins_of(service) catch |err| {
            if (err != error.Refused) return err;
            const reason = try std.fmt.allocPrint(commands.arena, "the BMC {f}: {s}", .{ VisibleText{ .text = service.name }, commands.trust.reason });
            _ = try commands.reporter.refuse_host(reason, service.name, null);
            return null;
        };
        const password = commands.secrets.get(commands.configuration.resources.secrets.get(service.password)) catch |err| {
            if (err != error.Refused) return err;
            _ = try commands.reporter.refuse_command(commands.secrets.reason);
            return null;
        };
        return .{ .service = service, .password = password, .pins = pins };
    }

    /// Prints what failed at the BMC, and for which host.
    fn refuse_step(commands: *const RedfishCommands, login: *const Login, host: ?ComputerSystem, err: anyerror) !bool {
        if (err == error.OutOfMemory) return err;
        const place = if (host) |system|
            try std.fmt.allocPrint(commands.arena, "{f}, at the BMC {f}", .{ VisibleText{ .text = system.name }, VisibleText{ .text = login.service.name } })
        else
            try std.fmt.allocPrint(commands.arena, "the BMC {f}", .{VisibleText{ .text = login.service.name }});
        const reason = try std.fmt.allocPrint(commands.arena, "{s}: {s}{s}{s}", .{ place, try commands.reason_of(login, err), login.after_failure[0], login.after_failure[1] });
        return commands.reporter.refuse_host(reason, login.service.name, if (host) |system| system.name else null);
    }

    fn reason_of(commands: *const RedfishCommands, login: *const Login, err: anyerror) ![]const u8 {
        const arena = commands.arena;
        return switch (err) {
            error.NoSuchSystem => commands.other_system(&login.session),
            error.SameHost => std.fmt.allocPrint(arena, "it is the same host as {f} of the file. Declare each host once", .{VisibleText{ .text = login.same_host }}),
            error.Refused => commands.words_of(login.session.refusal.?),
            error.LoginRefused => std.fmt.allocPrint(arena, "{s}. Correct username in the file, or write the password again with castor secrets set. castor does not try again, because a BMC can lock the account", .{try commands.words_of(login.session.refusal.?)}),
            error.TlsRefused => bmc_trust.tls_reason(arena, login.client.http.alert.?, login.service),
            // colibri does not say whether the BMC took the connection.
            error.NotConnected => if (login.has_tls()) "castor could not connect to it, or it closed the connection in the TLS handshake. Check the url of the redfish.service, and that the BMC is on" else error_text(err).?,
            else => error_text(err) orelse std.fmt.allocPrint(arena, "the connection failed ({t}). Check the network to the BMC, and try again", .{err}),
        };
    }

    fn words_of(commands: *const RedfishCommands, refusal: redfish.session.Refusal) ![]const u8 {
        const is_login = refusal.status == 401 or std.mem.endsWith(u8, refusal.path, "/Sessions");
        const start = if (is_login)
            try std.fmt.allocPrint(commands.arena, "it refused the login with the status {d}", .{refusal.status})
        else
            try std.fmt.allocPrint(commands.arena, "it refused {t} {f} with the status {d}", .{ refusal.method, VisibleText{ .text = refusal.path }, refusal.status });
        const text = refusal.text orelse return start;
        return std.fmt.allocPrint(commands.arena, "{s}: {f}", .{ start, VisibleText{ .text = std.mem.trimEnd(u8, text, ". ") } });
    }

    fn other_system(commands: *const RedfishCommands, session: *const Session) ![]const u8 {
        const start = "the BMC has no host with this serial_number and uuid";
        const other = session.other_system orelse return start ++ ", and no other one";
        return std.fmt.allocPrint(commands.arena, start ++ ". It has one with the serial number {f} and the UUID {f}", .{
            VisibleText{ .text = other.serial_number orelse "none" }, VisibleText{ .text = other.uuid orelse "none" },
        });
    }
};

/// Reads the drive again, because somebody can have changed it since castor read all hosts.
fn insert(login: *Login, host: ComputerSystem, media: VirtualMedia) !void {
    const session = &login.session;
    try session.open();
    var drive = try session.find_drive(try session.find_system(identity_of(host)));
    if (drive.values.inserted_image()) |url| {
        if (std.mem.eql(u8, url, media.image)) return;
        drive = try session.eject_image(drive);
        login.after_failure[0] = ". castor had already ejected the old image";
    }
    try session.insert_image(drive, media.image);
}

/// Restarts the host, and makes that boot start from its ISO image. It checks all that castor can know before the first change,
/// so that a refusal leaves the host as it was.
fn boot_iso(login: *Login, host: ComputerSystem, media: VirtualMedia, is_forced: bool) !redfish.session.ResetPlan {
    const session = &login.session;
    try session.open();
    const system = try session.find_system(identity_of(host));
    const url = (try session.find_drive(system)).values.inserted_image() orelse return error.NoImage;
    if (!std.mem.eql(u8, url, media.image)) return error.OtherImage;
    const reset = try Session.plan_reset(system, is_forced);
    const boot = try session.plan_boot(system);
    session.boot_from_cd_once(boot) catch |err| {
        const is_unchanged = is_refusal(err) and session.refusal.?.method == .PATCH;
        if (!is_unchanged) login.restore_boot(boot);
        return err;
    };
    session.reset(reset) catch |err| {
        // castor restores the boot device in both cases. When the host does not restart now, a later restart would start the image.
        if (!is_refusal(err)) login.after_failure[0] = ". castor does not know whether the host restarts now, so look at its console";
        login.restore_boot(boot);
        return err;
    };
    return reset;
}

fn is_refusal(err: anyerror) bool {
    return err == error.Refused or err == error.LoginRefused;
}

fn is_image(actual: ?[]const u8, wanted: []const u8) bool {
    return std.mem.eql(u8, actual orelse return false, wanted);
}

fn identity_of(host: ComputerSystem) redfish.session.Identity {
    return .{ .serial_number = host.serial_number, .uuid = host.uuid };
}

fn has_secret_place(url: []const u8) bool {
    return std.mem.findAny(u8, url, "@?#") != null;
}

/// Null for an error of the connection.
fn error_text(err: anyerror) ?[]const u8 {
    return switch (err) {
        error.InvalidAnswer, error.InvalidHttp, error.CompressedAnswer => "its answer is not one of Redfish. Check the url of the redfish.service",
        error.AnswerTooLong => "its answers are larger than castor's limits",
        error.LoginTooLong => "the username and the password are too long",
        error.NotConnected => "nothing listens at its url. Check the url of the redfish.service, and that the BMC is on",
        error.Timeout => std.fmt.comptimePrint("it did not answer in {d} seconds", .{castor.limits.redfish_read_seconds_max}),
        error.SeveralSystems => "the BMC has more than one host with this identity. Give both serial_number and uuid",
        error.NoDrive => "the BMC shows no virtual CD drive for this host. Check that the BMC has the license for virtual media",
        error.SharedDrive => "the BMC gives several hosts the same virtual CD drive, so castor cannot know which host gets the image",
        error.ImageNotInserted => "the BMC did not show the image in the drive in time. Check that the BMC can open the URL of the image. castor apply --dry-run shows what is in the drive",
        error.ImageNotEjected => "the BMC still shows the old image in the drive. Eject it in the web interface of the BMC",
        error.NoCdBoot => "the BMC does not offer a CD drive as a boot device. Choose the drive in the boot menu of the firmware",
        error.BootNotSet => "the BMC did not keep the boot device, so castor did not restart the host",
        error.BootNotOnce => "the BMC would start from the image at each restart, and not once, so castor did not restart the host",
        error.UnknownPowerState => "the BMC does not say that the host is on or off. Try again later",
        error.NoStart => "the host is off, and the BMC cannot start it through Redfish. Start it in the web interface of the BMC, and run the command again",
        error.NoGracefulRestart => "the BMC does not have GracefulRestart. Add --force to use ForceRestart, which does not stop the operating system first",
        error.NoForceRestart => "the BMC does not have ForceRestart. Remove --force to use GracefulRestart",
        error.NoImage => "the drive is empty. Run castor apply first",
        error.OtherImage => "the drive has another image than the file. Run castor apply first",
        else => null,
    };
}
