//! Looks up the addresses of a server by its name, in the hosts file and with DNS. cocuyo reads the settings of the system
//! and sends the questions.
const std = @import("std");
const castor = @import("castor");
const cocuyo = @import("cocuyo");
const cocuyo_rotor = @import("cocuyo_rotor");
const cocuyo_system = @import("cocuyo_system");
const colibri = @import("colibri");
const rotor = @import("rotor");

const Address = colibri.client.Address;
const Io = std.Io;
const limits = castor.limits;

pub const Error = error{
    /// The name does not exist, or it has no address.
    NameNotFound,
    /// No DNS server gave an answer that castor can use.
    NameServerFailed,
    /// castor cannot read /etc/resolv.conf or /etc/hosts.
    NameSettingsUnreadable,
    /// The operating system gave no memory, no socket or no random number.
    NoResources,
};

/// The addresses of one family.
const Family = struct {
    kind: cocuyo.Kind,
    handle: ?cocuyo.Handle = null,
    addresses: [limits.http_addresses_per_family_max]Address = undefined,
    len: usize = 0,
    /// The DNS servers said nothing about this family.
    has_failed: bool = false,

    fn keep(family: *Family, found: []const cocuyo.Address) void {
        family.len = @min(found.len, family.addresses.len);
        for (found[0..family.len], family.addresses[0..family.len]) |*address, *kept| kept.* = .init(address.slice(), 0);
    }
};

/// It must not move after `start`.
pub const NameLookup = struct {
    resolver: Resolver,
    results: rotor.Task,
    storage: cocuyo_system.Storage,
    /// They have slices of `storage`. A test sets other ones before the first lookup.
    settings: ?cocuyo_system.Settings,
    is_started: bool,
    /// IPv4 comes first. A computer with no IPv4 refuses such an address at once, and a computer with broken IPv6 makes castor
    /// wait for each IPv6 address.
    families: [2]Family,

    const Resolver = cocuyo_rotor.Resolver(.{ .lookups = 2, .reactor = .attached, .group_buffers = 8 });
    pub const operations_max = Resolver.loop_operations;
    pub const addresses_max = 2 * limits.http_addresses_per_family_max;

    /// Returns the question for the DNS servers, or null when the lookup is complete without them. A computer whose DNS does not
    /// work can so still use the names of its hosts file. `name` is the whole name: castor adds no domain of the search list.
    pub fn find_in_files(lookup: *NameLookup, io: Io, name: []const u8) Error!?cocuyo.Question {
        lookup.families = .{ .{ .kind = .a }, .{ .kind = .aaaa } };
        if (lookup.settings == null) {
            lookup.settings = cocuyo_system.read(io, null, &lookup.storage, .{}) catch return error.NameSettingsUnreadable;
        }
        const question = cocuyo.Question.parse(name, .a) catch return error.NameNotFound;
        for (lookup.settings.?.config.lookups) |source| switch (source) {
            .file => if (lookup.find_in_hosts(&question.name)) return null,
            .dns => return question,
        };
        return null;
    }

    /// Before the first question. `shared` belongs to a reactor that ticked once. After an error, the caller stops the resolver if
    /// `is_started` is true.
    pub fn start(lookup: *NameLookup, io: Io, shared: *rotor.SharedLoop) Error!void {
        if (lookup.is_started) return;
        var seed: [8]u8 = undefined;
        io.randomSecure(&seed) catch return error.NoResources;
        lookup.results = .init(NameLookup, "results", take_results);
        lookup.resolver.init(.{ .loop = shared, .group = .default, .results = &lookup.results }, &lookup.settings.?.config, null, @bitCast(seed), shared.now_ns()) catch |err| {
            // After the other errors, the resolver can have sockets that wait for an answer.
            lookup.is_started = err != error.UdpPayloadTooLarge;
            return error.NoResources;
        };
        lookup.is_started = true;
    }

    fn find_in_hosts(lookup: *NameLookup, name: *const cocuyo.Name) bool {
        for (&lookup.families, [_]cocuyo.Family{ .ipv4, .ipv6 }) |*family, wanted| {
            var found: [limits.http_addresses_per_family_max]cocuyo.Address = undefined;
            family.keep(found[0..lookup.settings.?.hosts.find(name, wanted, &found)]);
        }
        return lookup.families[0].len + lookup.families[1].len > 0;
    }

    /// Sends the question for each family. The ticks of the reactor do the rest, until `is_done`.
    pub fn ask(lookup: *NameLookup, question: *const cocuyo.Question) Error!void {
        for (&lookup.families) |*family| {
            var asked = question.*;
            asked.kind = family.kind;
            // The resolver has a slot for each family.
            family.handle = lookup.resolver.start(&asked, 0) catch return error.NoResources;
        }
    }

    fn take_results(lookup: *NameLookup) void {
        while (lookup.resolver.take(0)) |result| {
            for (&lookup.families) |*family| {
                const handle = family.handle orelse continue;
                if (!std.meta.eql(handle, result.handle)) continue;
                family.handle = null;
                switch (result.outcome) {
                    .answer => |answer| family.keep(answer.addresses),
                    .failure => |failure| family.has_failed = failure.err != error.NameNotFound and failure.err != error.NoData,
                }
            }
        }
    }

    pub fn is_done(lookup: *const NameLookup) bool {
        return lookup.families[0].handle == null and lookup.families[1].handle == null;
    }

    /// Ends the questions that have no answer yet, and gives their slots back. It needs no tick.
    pub fn abandon(lookup: *NameLookup) void {
        for (lookup.families) |family| {
            if (family.handle) |handle| lookup.resolver.cancel(handle, 0);
        }
        lookup.take_results();
        std.debug.assert(lookup.is_done());
    }

    /// What the lookup found, after `is_done`.
    pub fn addresses(lookup: *const NameLookup, memory: *[addresses_max]Address) Error![]const Address {
        std.debug.assert(lookup.is_done());
        var len: usize = 0;
        var has_failed = false;
        for (&lookup.families) |*family| {
            @memcpy(memory[len..][0..family.len], family.addresses[0..family.len]);
            len += family.len;
            has_failed = has_failed or family.has_failed;
        }
        if (len > 0) return memory[0..len];
        return if (has_failed) error.NameServerFailed else error.NameNotFound;
    }
};
