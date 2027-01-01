//! Checks of a resource against the data sources: the owner of a VPC, and the blocks of the subnets.
const std = @import("std");
const alondra = @import("alondra");
const data_source = @import("data_source.zig");
const ipv4_block = @import("../ipv4_block.zig");
const limits = @import("../../limits.zig");
const network = @import("network.zig");
const resource_list = @import("../resource_list.zig");
const scope_module = @import("../scope.zig");

const DataSource = data_source.DataSource;
const Error = alondra.Error;
const Handle = alondra.Handle;
const Ipv4Block = ipv4_block.Ipv4Block;
const ResourceList = resource_list.ResourceList;
const Scope = scope_module.Scope;
const Vpc = network.Vpc;

/// Refuses a resource that only the owner of a VPC can make, when another account shares the VPC with the one of the file.
/// Each of `parameters` has a VPC, a subnet, or a list of them.
pub fn check_owners(scope: Scope, declared: anytype, comptime parameters: anytype) Error!void {
    inline for (parameters) |parameter| {
        const value = @field(declared, parameter);
        switch (@typeInfo(@TypeOf(value))) {
            .optional => if (value) |handle| try check_owner(scope, parameter, handle),
            .pointer => for (value, 0..) |handle, index| try check_owner(scope.at(.{ .list = parameter, .index = index }), null, handle),
            else => try check_owner(scope, parameter, value),
        }
    }
}

fn check_owner(scope: Scope, parameter: ?[]const u8, handle: anytype) Error!void {
    const vpc = if (@TypeOf(handle) == Handle(Vpc)) handle else scope.resources.get(handle).vpc;
    const source = data_source.find(scope.resources, vpc) orelse return;
    const answer = source.answer orelse return scope.leave_unchecked(parameter, data_source.position_of(vpc).?, "owner", .after_read);
    const owner = answer.owner_id.?;
    const account = scope.resources.get(scope.resources.get(source.region).account);
    if (std.mem.eql(u8, owner, account.id)) return;
    scope.mistake.help.print("Declare it in the account {s}, or ask its owner", .{owner});
    return scope.refuse(parameter, "the account {s} shares the VPC {s} with {s}, and only its owner can add this resource", .{ owner, answer.id, account.id });
}

const Overlap = union(enum) {
    no,
    yes,
    /// The value of the data source that castor needs to know.
    unknown: []const u8,
};

/// Whether the blocks of a declared subnet and of a data source overlap in one VPC.
fn overlap_of(resources: *const ResourceList, block: Ipv4Block, vpc: Handle(Vpc), source: *const DataSource) Overlap {
    if (source.known != .subnet) return .no;
    const subnet = source.known.subnet;
    const is_same = data_source.is_same_vpc(resources, vpc, subnet.vpc);
    if (is_same == false) return .no;
    // After the read, a subnet without a block has only IPv6.
    const text = subnet.cidr_block orelse return if (source.answer == null) .{ .unknown = "cidr_block" } else .no;
    if (!block.overlaps(network.parse_checked(text))) return .no;
    return if (is_same == null) .{ .unknown = "vpc" } else .yes;
}

/// Refuses an `aws_subnet` whose block overlaps that of a subnet that castor only reads.
pub fn check_subnet(scope: Scope, subnet: network.Subnet) Error!void {
    const parameter = "cidr_block";
    if (data_source.position_of(subnet.vpc)) |position| try scope.leave_unchecked(parameter, position, "subnet", .not_read);
    const index: u32 = @intCast(scope.resources.entries.items.len);
    var is_waiting = false;
    for (scope.resources.providers.aws.data_sources.items, 0..) |*source, position| {
        switch (overlap_of(scope.resources, subnet.block(), subnet.vpc, source)) {
            .no => {},
            .yes => return scope.refuse(parameter, "{s} overlaps {s}, the block of the subnet {s}", .{ subnet.cidr_block, source.known.subnet.cidr_block.?, source.known.name() }),
            .unknown => |needs| {
                if (!is_waiting) try wait_for_overlap(scope, index, @intCast(position), needs);
                is_waiting = true;
            },
        }
    }
}

/// Refuses a data source whose block overlaps that of an earlier `aws_subnet`.
pub fn check_read_subnet(scope: Scope, position: u32) Error!void {
    const source = &scope.resources.providers.aws.data_sources.items[position];
    const waiting = find_waiting(scope);
    for (scope.resources.entries.items, 0..) |*entry, index| {
        const declared = entry.as(network.Subnet) orelse continue;
        switch (overlap_of(scope.resources, declared.block(), declared.vpc, source)) {
            .no => {},
            .yes => return scope.fail("{s}, the block of the subnet {s}, overlaps {s}, the block of the aws_subnet {s}", .{ source.known.subnet.cidr_block.?, source.known.name(), declared.cidr_block, declared.name }),
            .unknown => |needs| if (!waiting.isSet(index)) try wait_for_overlap(scope, @intCast(index), position, needs),
        }
    }
}

/// The indices of each `aws_subnet` that has the line of `wait_for_overlap`.
fn find_waiting(scope: Scope) std.StaticBitSet(limits.resources_max) {
    var waiting: std.StaticBitSet(limits.resources_max) = .initEmpty();
    for (scope.unchecked.items) |unchecked| {
        if (scope.resources.providers.aws.data_sources.items[unchecked.data_source].known != .subnet) continue;
        if (std.mem.eql(u8, unchecked.parameter, "cidr_block")) waiting.set(unchecked.resource);
    }
    return waiting;
}

/// Records that the overlap waits for the read. An `aws_subnet` gets one such line for all data sources, because it can wait
/// for each of them.
fn wait_for_overlap(scope: Scope, resource: u32, position: u32, needs: []const u8) Error!void {
    try scope.add_unchecked(.{ .resource = resource, .parameter = "cidr_block", .data_source = position, .needs = needs, .reason = .after_read });
}
