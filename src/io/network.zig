//! The event loop of castor. The HTTP clients and the name lookup share one rotor reactor on one thread.
const std = @import("std");
const castor = @import("castor");
const cocuyo = @import("cocuyo");
const cocuyo_rotor = @import("cocuyo_rotor");
const colibri = @import("colibri");
const rotor = @import("rotor");

const Address = colibri.client.Address;
const Allocator = std.mem.Allocator;
const Io = std.Io;
const limits = castor.limits;
const HostResolver = cocuyo_rotor.HostResolver;

pub const LookupError = error{
    /// The name is not valid, does not exist, or has no address.
    NameNotFound,
    /// No DNS server returned a usable answer in the time limit.
    NameServerFailed,
    /// castor cannot read /etc/resolv.conf or /etc/hosts.
    NameSettingsUnreadable,
    /// The operating system could not provide memory, a socket or random bytes.
    NoResources,
    /// The lookup was canceled.
    Canceled,
};

pub const Network = struct {
    reactor: Reactor,
    reactor_memory: [Reactor.memory_bytes(&reactor_options)]u8 align(rotor.memory_alignment),
    is_started: bool,
    /// The number of open HTTP clients.
    open_clients: usize,
    resolver: HostResolver,
    /// The time limit for a name lookup.
    lookup_seconds_max: u64,

    pub const ColibriClient = colibri.Client(.{ .quic = false, .requests = 1, .connection_requests = 1, .reactor = .attached });
    const Reactor = rotor.Reactor(rotor.Loop);
    const reactor_options: Reactor.Options = .{
        .loop = .{ .operations = HostResolver.loop_operations + limits.http_clients_max * ColibriClient.operations_max },
    };
    pub const addresses_max = 2 * limits.http_addresses_per_family_max;

    /// Opens no socket. The first name lookup or connection starts the reactor.
    pub fn create(gpa: Allocator, io: Io) Allocator.Error!*Network {
        const network = try gpa.create(Network);
        network.is_started = false;
        network.open_clients = 0;
        // Each name is complete, so the search list is not necessary.
        network.resolver.init(io, &network.reactor, .{ .use_search_list = false });
        network.lookup_seconds_max = limits.name_lookup_seconds_max;
        return network;
    }

    /// Call this after every client has closed.
    pub fn destroy(network: *Network, gpa: Allocator) void {
        std.debug.assert(network.open_clients == 0);
        network.resolver.deinit();
        if (network.is_started) network.reactor.deinit();
        gpa.destroy(network);
    }

    /// Returns the reactor for an HTTP client. The client calls `remove_client` when it closes.
    pub fn add_client(network: *Network) error{NoResources}!*rotor.SharedLoop {
        std.debug.assert(network.open_clients < limits.http_clients_max);
        try network.start_or_update_clock();
        network.open_clients += 1;
        return network.reactor.shared();
    }

    pub fn remove_client(network: *Network) void {
        network.open_clients -= 1;
    }

    /// The clock of the reactor changes only in a tick, and castor can do other work between ticks.
    fn start_or_update_clock(network: *Network) error{NoResources}!void {
        if (network.is_started) return network.tick(0);
        network.reactor.init(&network.reactor_memory, &reactor_options) catch return error.NoResources;
        errdefer network.reactor.deinit();
        // The first tick sets the clock.
        try network.tick(0);
        network.is_started = true;
    }

    /// Processes the events that are ready. If there are none, waits up to `wait_ns`.
    pub fn tick(network: *Network, wait_ns: u64) error{NoResources}!void {
        var events: [16]rotor.Event = undefined;
        const count = network.reactor.tick(&events, @min(wait_ns, rotor.constants.wait_ns_max)) catch return error.NoResources;
        // The reactor delivers each event to an HTTP client or to the name lookup.
        std.debug.assert(count == 0);
    }

    /// Runs the reactor until `client` has stopped. Call `client.shutdown` first.
    pub fn run_until_stopped(network: *Network, client: *const ColibriClient) void {
        var failures: usize = 0;
        while (!client.stopped()) {
            network.tick(rotor.constants.wait_ns_max) catch {
                failures += 1;
                // The operating system can still write to the memory of `client`, so it is not safe to continue.
                if (failures == failed_ticks_max) @panic("cannot close the connections: the event loop fails");
            };
        }
    }

    const failed_ticks_max = 100;

    /// Resolves a name with the hosts file and DNS. The result is in `memory`.
    pub fn resolve(network: *Network, name: []const u8, memory: *[addresses_max]Address) LookupError![]const Address {
        try network.start_or_update_clock();
        const resolved = network.resolver.resolve(name, network.lookup_seconds_max * std.time.ns_per_s) catch |err| return switch (err) {
            error.InvalidName, error.HostNotFound => error.NameNotFound,
            error.ServersFailed, error.Timeout => error.NameServerFailed,
            error.ResolvConfUnreadable, error.HostsUnreadable => error.NameSettingsUnreadable,
            error.NoResources => error.NoResources,
            error.Canceled => error.Canceled,
        };
        return select_addresses(resolved, memory);
    }
};

/// Puts IPv4 first, and limits the number of addresses of each family. IPv4 is first because a computer without IPv4 refuses such
/// a connection at once. On a computer with broken IPv6, a connection to an IPv6 address waits for its time limit.
fn select_addresses(resolved: []const cocuyo.Address, memory: *[Network.addresses_max]Address) []const Address {
    var len: usize = 0;
    for ([_]cocuyo.Family{ .ipv4, .ipv6 }) |family| {
        const end = len + limits.http_addresses_per_family_max;
        for (resolved) |*address| {
            if (address.family != family or len == end) continue;
            memory[len] = .init(address.slice(), 0);
            len += 1;
        }
    }
    return memory[0..len];
}

test {
    _ = @import("network_test.zig");
}
