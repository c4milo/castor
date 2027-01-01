//! The event loop of castor's connections. The HTTP clients and the lookup of names use one reactor of rotor, on one thread.
const std = @import("std");
const castor = @import("castor");
const colibri = @import("colibri");
const name_lookup = @import("name_lookup.zig");
const rotor = @import("rotor");

const Address = colibri.client.Address;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const limits = castor.limits;
const NameLookup = name_lookup.NameLookup;

pub const LookupError = name_lookup.Error;

pub const Network = struct {
    io: Io,
    reactor: Reactor,
    reactor_memory: [Reactor.memory_bytes(&reactor_options)]u8 align(rotor.memory_alignment),
    is_started: bool,
    /// The HTTP clients that are open.
    clients: usize,
    lookup: NameLookup,
    /// How long castor waits for the addresses of a name.
    lookup_seconds_max: u64,

    pub const HttpClient = colibri.Client(.{ .quic = false, .requests = 1, .connection_requests = 1, .reactor = .attached });
    const Reactor = rotor.Reactor(rotor.Loop);
    const reactor_options: Reactor.Options = .{
        .loop = .{ .operations = NameLookup.operations_max + limits.http_clients_max * HttpClient.operations_max },
    };
    pub const addresses_max = NameLookup.addresses_max;

    /// It opens nothing. The reactor starts with the first connection.
    pub fn create(gpa: Allocator, io: Io) Allocator.Error!*Network {
        const network = try gpa.create(Network);
        network.io = io;
        network.is_started = false;
        network.clients = 0;
        network.lookup.is_started = false;
        network.lookup.settings = null;
        network.lookup_seconds_max = limits.http_lookup_seconds_max;
        return network;
    }

    /// After each client has closed.
    pub fn destroy(network: *Network, gpa: Allocator) void {
        std.debug.assert(network.clients == 0);
        network.stop_lookup();
        if (network.is_started) network.reactor.deinit();
        gpa.destroy(network);
    }

    fn stop_lookup(network: *Network) void {
        const lookup = &network.lookup;
        if (!lookup.is_started) return;
        lookup.resolver.deinit();
        network.run_until_stopped(&lookup.resolver);
        lookup.resolver.close();
        lookup.is_started = false;
    }

    /// Gives an HTTP client the reactor, until `leave`.
    pub fn join(network: *Network) error{NoResources}!*rotor.SharedLoop {
        std.debug.assert(network.clients < limits.http_clients_max);
        try network.start();
        network.clients += 1;
        return network.reactor.shared();
    }

    pub fn leave(network: *Network) void {
        network.clients -= 1;
    }

    /// Starts the reactor, or sets its clock again. The clock stands still between two ticks, and castor can do other work there.
    fn start(network: *Network) error{NoResources}!void {
        if (network.is_started) return network.tick(0);
        network.reactor.init(&network.reactor_memory, &reactor_options) catch return error.NoResources;
        errdefer network.reactor.deinit();
        // The first tick sets the clock.
        try network.tick(0);
        network.is_started = true;
    }

    /// Does the work that is ready. Without any, it first waits `wait_ns` or less.
    pub fn tick(network: *Network, wait_ns: u64) error{NoResources}!void {
        var events: [16]rotor.Event = undefined;
        const count = network.reactor.tick(&events, @min(wait_ns, rotor.constants.wait_ns_max)) catch return error.NoResources;
        // Each operation belongs to an HTTP client or to the lookup, and the reactor gives them their events.
        std.debug.assert(count == 0);
    }

    /// Runs the reactor until `part` uses nothing of it. `part` is an HTTP client or a resolver that got the order to stop.
    pub fn run_until_stopped(network: *Network, part: anytype) void {
        var failures: usize = 0;
        while (!part.stopped()) {
            network.tick(rotor.constants.wait_ns_max) catch {
                failures += 1;
                // The operating system can still write to the memory of `part`, so castor must not go on.
                if (failures == failed_ticks_max) @panic("the operating system does not say when a connection has ended");
            };
        }
    }

    const failed_ticks_max = 100;

    /// Looks up a name in the hosts file and with DNS. The result is in `memory`.
    pub fn find(network: *Network, name: []const u8, memory: *[addresses_max]Address) LookupError![]const Address {
        try network.start();
        const lookup = &network.lookup;
        const question = try lookup.find_in_files(network.io, name) orelse return lookup.addresses(memory);
        lookup.start(network.io, network.reactor.shared()) catch |err| {
            network.stop_lookup();
            return err;
        };
        errdefer lookup.abandon();
        try lookup.ask(&question);
        const end = network.reactor.now_ns() + network.lookup_seconds_max * std.time.ns_per_s;
        while (!lookup.is_done()) {
            const now = network.reactor.now_ns();
            if (now >= end) lookup.abandon() else try network.tick(end - now);
        }
        return lookup.addresses(memory);
    }
};

test {
    _ = @import("network_test.zig");
}
