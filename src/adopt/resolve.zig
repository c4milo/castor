//! Decides what `castor adopt` writes: which resources and data sources, in which order, and with which names and variables.
const std = @import("std");
const adoption_reader = @import("../resources/aws/adoption_reader.zig");
const draft_module = @import("draft.zig");
const limits = @import("../limits.zig");

const Allocator = std.mem.Allocator;
const Draft = draft_module.Draft;
const Error = draft_module.Error;
const Resource = draft_module.Resource;

/// The function that a variable must not hide. A variable ends with a type, an ID or a region, and of the functions outside a
/// module, only this one does.
const function_outside_module = "cidr_subnet";

/// The names and the variables that are in use.
pub const Resolver = struct {
    names: NameMap,
    variables: std.StringHashMapUnmanaged(void),
    /// The variables of the last run.
    texts: std.ArrayList(u8),

    /// What castor finds a resource by. Some types ignore the case of a name, so this ignores it for all.
    const NameKey = struct { function: []const u8, region: u32, name: []const u8 };
    /// The number of resources with a name, and the position of the one that castor manages, or of the one with the first ID.
    const NameUse = struct { count: u32 = 0, first: u32 };
    const NameMap = std.HashMapUnmanaged(NameKey, NameUse, NameContext, std.hash_map.default_max_load_percentage);

    const NameContext = struct {
        pub fn hash(_: NameContext, key: NameKey) u64 {
            var hasher: std.hash.Wyhash = .init(key.region);
            hasher.update(key.function);
            for (key.name) |byte| hasher.update(&.{std.ascii.toLower(byte)});
            return hasher.final();
        }

        pub fn eql(_: NameContext, a: NameKey, b: NameKey) bool {
            return a.region == b.region and std.mem.eql(u8, a.function, b.function) and std.ascii.eqlIgnoreCase(a.name, b.name);
        }
    };

    pub fn init(gpa: Allocator) Allocator.Error!Resolver {
        var names: NameMap = .empty;
        errdefer names.deinit(gpa);
        try names.ensureTotalCapacity(gpa, limits.resources_max);
        var variables: std.StringHashMapUnmanaged(void) = .empty;
        errdefer variables.deinit(gpa);
        try variables.ensureTotalCapacity(gpa, limits.resources_max + limits.regions_max + limits.adopt_lookups_max + 1);
        return .{ .names = names, .variables = variables, .texts = try .initCapacity(gpa, limits.adopt_variable_text_bytes_max) };
    }

    pub fn deinit(resolver: *Resolver, gpa: Allocator) void {
        resolver.names.deinit(gpa);
        resolver.variables.deinit(gpa);
        resolver.texts.deinit(gpa);
        resolver.* = undefined;
    }

    /// Fills `order` and `lookups`, and the variable of each resource in them. It leaves out each resource that cannot be in the code. Call it
    /// again after a check has refused a resource. The variables stay valid until then. `project` is that of the code.
    pub fn run(resolver: *Resolver, draft: *Draft, project: ?[]const u8) Error!void {
        for (draft.resources.items) |*resource| resource.left_out = resource.refusal;
        leave_out_dependents(draft);
        // This leaves out the cycles, so that none of their resources takes a name from one that can be in the code.
        order_resources(draft);
        resolver.count_names(draft, project);
        // A resource that has lost its name to another one can leave others without it.
        leave_out_dependents(draft);
        order_resources(draft);
        try find_lookups(draft);
        try resolver.choose_names(draft);
        try resolver.choose_variables(draft);
    }

    fn count_names(resolver: *Resolver, draft: *Draft, project: ?[]const u8) void {
        resolver.names.clearRetainingCapacity();
        // A name that castor has set stays with its resource. Another project can use the same name.
        for (draft.resources.items, 0..) |*resource, index| {
            const left_out = resource.left_out orelse continue;
            if (left_out.reason == .managed and is_in_project(resource, project)) resolver.use_name(draft, left_out.detail, index);
        }
        for (draft.resources.items, 0..) |*resource, index| {
            if (resource.left_out == null) resolver.use_name(draft, resource.name orelse continue, index);
        }
        for (draft.resources.items, 0..) |*resource, index| {
            if (resource.left_out != null or !resource.has_fixed_name) continue;
            const use = resolver.names.get(key_of(resource, resource.name.?)).?;
            if (use.first != index) resource.left_out = .{ .reason = .same_name, .detail = draft.resources.items[use.first].id };
        }
    }

    fn is_in_project(resource: *const Resource, project: ?[]const u8) bool {
        return std.mem.eql(u8, resource.castor_project orelse return false, project orelse return false);
    }

    fn use_name(resolver: *Resolver, draft: *const Draft, name: []const u8, index: usize) void {
        const resources = draft.resources.items;
        const entry = resolver.names.getOrPutAssumeCapacity(key_of(&resources[index], name));
        const use = entry.value_ptr;
        if (!entry.found_existing) use.* = .{ .first = @intCast(index) };
        use.count += 1;
        // The provider can give the resources in any order. One that castor manages keeps its place.
        const first = &resources[use.first];
        if (first.left_out == null and std.mem.lessThan(u8, resources[index].id, first.id)) use.first = @intCast(index);
    }

    fn key_of(resource: *const Resource, name: []const u8) NameKey {
        return .{ .function = resource.function, .region = resource.region, .name = name };
    }

    /// Adds the ID to each name that several resources of a type have in a region.
    fn choose_names(resolver: *Resolver, draft: *Draft) Error!void {
        for (draft.order.items) |index| {
            const resource = &draft.resources.items[index];
            const name = resource.name orelse continue;
            // A second run does not find a name with an ID, which nobody else has.
            const use = resolver.names.get(key_of(resource, name)) orelse continue;
            if (use.count == 1 or resource.has_fixed_name) continue;
            const has_space = name.len + 1 + resource.id.len <= limits.tag_value_characters_max;
            resource.name = if (has_space) try draft.print("{s}-{s}", .{ name, resource.id }) else resource.id;
        }
    }

    fn choose_variables(resolver: *Resolver, draft: *Draft) Error!void {
        resolver.variables.clearRetainingCapacity();
        resolver.texts.clearRetainingCapacity();
        resolver.variables.putAssumeCapacity(function_outside_module, {});
        for (draft.regions.items) |*region| {
            region.variable = try resolver.snake_case(region.name);
            resolver.variables.putAssumeCapacity(region.variable, {});
        }
        for (draft.lookups.items) |*lookup| {
            lookup.variable = try resolver.snake_case(lookup.id);
            resolver.variables.putAssumeCapacity(lookup.variable, {});
        }
        for (draft.order.items) |index| {
            const resource = &draft.resources.items[index];
            if (!resource.needs_adopt) continue;
            const name = try resolver.variable_of(resource);
            resource.variable = for (0..3) |attempt| {
                const variable = switch (attempt) {
                    0 => name,
                    1 => try resolver.print("{s}_{s}", .{ name, draft.regions.items[resource.region].variable }),
                    else => try resolver.print("{s}_{s}", .{ name, try resolver.snake_case(resource.id) }),
                };
                const entry = resolver.variables.getOrPutAssumeCapacity(variable);
                if (!entry.found_existing) break variable;
            } else return error.TooManyResults;
        }
    }

    /// A variable such as `web_vpc`, from the name and the type.
    fn variable_of(resolver: *Resolver, resource: *const Resource) Error![]const u8 {
        const function = resource.function;
        const type_name = function[std.mem.findScalarLast(u8, function, '.').? + 1 ..];
        const text = resource.name orelse resource.id;
        const name = try resolver.snake_case(text);
        if (name.len == 0) return resolver.snake_case(resource.id);
        const has_type = std.mem.eql(u8, name, type_name) or (std.mem.endsWith(u8, name, type_name) and name[name.len - type_name.len - 1] == '_');
        if (!std.ascii.isAlphabetic(name[0])) return resolver.print("{s}_{s}", .{ type_name, name });
        // An ID starts with the type.
        return if (has_type or std.mem.endsWith(u8, text, resource.id)) name else resolver.print("{s}_{s}", .{ name, type_name });
    }

    /// Writes the ASCII letters in lower case and the digits, and `_` between the parts that other characters separate.
    fn snake_case(resolver: *Resolver, text: []const u8) Error![]const u8 {
        var buffer: [limits.adopt_variable_name_bytes_max]u8 = undefined;
        var len: usize = 0;
        for (text) |byte| {
            const is_word = std.ascii.isAlphanumeric(byte);
            if (!is_word and (len == 0 or buffer[len - 1] == '_')) continue;
            if (len == buffer.len) break;
            buffer[len] = if (is_word) std.ascii.toLower(byte) else '_';
            len += 1;
        }
        return resolver.print("{s}", .{std.mem.trimEnd(u8, buffer[0..len], "_")});
    }

    fn print(resolver: *Resolver, comptime format: []const u8, arguments: anytype) Error![]const u8 {
        const start = resolver.texts.items.len;
        resolver.texts.printBounded(format, arguments) catch return error.TooManyResults;
        return resolver.texts.items[start..];
    }
};

/// Leaves out each resource that needs one that the code cannot have, until no more change.
fn leave_out_dependents(draft: *Draft) void {
    // Each round leaves out one more resource at least, so the rounds end.
    for (0..draft.resources.items.len + 1) |_| {
        var is_stable = true;
        for (draft.resources.items) |*resource| {
            if (is_settled(resource)) continue;
            const id = find_missing(draft, resource) orelse continue;
            resource.left_out = .{ .reason = .needs, .detail = id };
            is_stable = false;
        }
        if (is_stable) return;
    }
}

/// Fills `cause` and `dependents`.
pub fn count_dependents(draft: *Draft) void {
    const resources = draft.resources.items;
    for (resources, 0..) |*resource, index| {
        resource.cause = index;
        // A chain has no resource twice, because a cycle has another reason.
        for (0..resources.len) |_| {
            const left_out = resources[resource.cause].left_out orelse break;
            if (left_out.reason != .needs) break;
            resource.cause = draft.index_of(draft.find(left_out.detail) orelse break);
        }
        if (resource.cause != index) resources[resource.cause].dependents += 1;
    }
}

/// Whether a missing resource changes nothing more. The table and the group that AWS makes with a VPC go with it.
fn is_settled(resource: *const Resource) bool {
    const left_out = resource.left_out orelse return false;
    return switch (left_out.reason) {
        .main_route_table, .default_security_group => false,
        else => true,
    };
}

/// The ID of the first resource that this one names, and that the code can neither declare nor look up.
fn find_missing(draft: *const Draft, resource: *const Resource) ?[]const u8 {
    var references = resource.references();
    while (references.next()) |id| {
        if (draft.find_declared(id) != null) continue;
        if (resource.changes_references or !can_look_up(draft, id)) return id;
    }
    return null;
}

fn can_look_up(draft: *const Draft, id: []const u8) bool {
    for (draft.unknown_ids.items) |unknown| {
        if (std.mem.eql(u8, unknown, id)) return false;
    }
    return adoption_reader.data_source_of(id) != null;
}

/// Adds a lookup for each resource that the code names and does not declare.
fn find_lookups(draft: *Draft) Error!void {
    draft.lookups.clearRetainingCapacity();
    for (draft.order.items) |index| {
        const resource = &draft.resources.items[index];
        var references = resource.references();
        while (references.next()) |id| {
            if (draft.find_declared(id) != null or draft.find_lookup(id) != null) continue;
            const lookup: draft_module.Lookup = .{ .function = adoption_reader.data_source_of(id).?, .id = id, .region = resource.region };
            draft.lookups.appendBounded(lookup) catch return error.TooManyResults;
        }
    }
}

/// Puts the resources in an order in which each one comes after those that it names, and leaves out those of a cycle.
fn order_resources(draft: *Draft) void {
    const order = &draft.order;
    order.clearRetainingCapacity();
    for (draft.resources.items, 0..) |*resource, index| {
        resource.line = 0;
        if (resource.left_out == null) order.appendAssumeCapacity(@intCast(index));
    }
    std.mem.sort(u32, order.items, draft, is_before);
    // `line` marks a resource that has its place. source.zig sets the real line.
    var placed: usize = 0;
    while (placed < order.items.len) {
        const next = find_ready(draft, order.items[placed..]) orelse break;
        const index = order.items[placed + next];
        std.mem.copyBackwards(u32, order.items[placed + 1 .. placed + next + 1], order.items[placed .. placed + next]);
        order.items[placed] = index;
        draft.resources.items[index].line = 1;
        placed += 1;
    }
    for (order.items[placed..]) |index| draft.resources.items[index].left_out = .{ .reason = .cycle };
    order.shrinkRetainingCapacity(placed);
}

/// The first resource whose references all have a place.
fn find_ready(draft: *const Draft, candidates: []const u32) ?usize {
    for (candidates, 0..) |index, position| {
        const resource = &draft.resources.items[index];
        var references = resource.references();
        while (references.next()) |id| {
            // `leave_out_dependents` has left out each resource that names a missing one, so castor looks up the others.
            const target = draft.find_declared(id) orelse continue;
            if (target.line == 0) break;
        } else return position;
    }
    return null;
}

fn is_before(draft: *const Draft, a: u32, b: u32) bool {
    const first = &draft.resources.items[a];
    const second = &draft.resources.items[b];
    if (first.region != second.region) return first.region < second.region;
    if (first.rank != second.rank) return first.rank < second.rank;
    const names = std.mem.order(u8, first.name orelse "", second.name orelse "");
    return if (names == .eq) std.mem.lessThan(u8, first.id, second.id) else names == .lt;
}

/// A draft with one region, for the tests.
const Test = struct {
    draft: Draft,
    resolver: Resolver,

    fn start() !Test {
        var draft: Draft = try .init(std.testing.allocator);
        errdefer draft.deinit(std.testing.allocator);
        draft.regions.appendAssumeCapacity(.{ .name = "us-east-1" });
        draft.regions.appendAssumeCapacity(.{ .name = "eu-west-1" });
        return .{ .draft = draft, .resolver = try .init(std.testing.allocator) };
    }

    fn end(self: *Test) void {
        self.draft.deinit(std.testing.allocator);
        self.resolver.deinit(std.testing.allocator);
    }

    fn add(self: *Test, function: []const u8, rank: u8, region: u32, id: []const u8, name: []const u8) !*Resource {
        return self.draft.add(.{ .function = function, .rank = rank, .region = region, .id = id, .needs_adopt = true, .name = name });
    }

    /// Expects the variables of the code in their order.
    fn expect(self: *Test, expected: []const []const u8) !void {
        try self.resolver.run(&self.draft, "shop");
        for (self.draft.order.items, 0..) |index, position| {
            if (position < expected.len) try std.testing.expectEqualStrings(expected[position], self.draft.resources.items[index].variable);
        }
        try std.testing.expectEqual(expected.len, self.draft.order.items.len);
    }
};

test "a variable has the name and the type once" {
    var self: Test = try .start();
    defer self.end();
    for ([_][2][]const u8{ .{ "vpc-1", "A web" }, .{ "vpc-2", "b--VPC" }, .{ "vpc-3", "vpc-3" }, .{ "vpc-4", "10 net" }, .{ "vpc-5", "é" }, .{ "vpc-6", "aws" } }) |one| _ = try self.add("aws.vpc", 0, 0, one[0], one[1]);
    try self.expect(&.{ "vpc_10_net", "a_web_vpc", "aws_vpc", "b_vpc", "vpc_3", "vpc_5" });
}

test "two resources with one name get their IDs, and one in another region gets its region" {
    var self: Test = try .start();
    defer self.end();
    _ = try self.add("aws.vpc", 0, 0, "vpc-1", "web");
    _ = try self.add("aws.vpc", 0, 1, "vpc-2", "web");
    try self.expect(&.{ "web_vpc", "web_vpc_eu_west_1" });
    _ = try self.add("aws.vpc", 0, 0, "vpc-3", "WEB");
    try self.expect(&.{ "web_vpc_3", "web_vpc_1", "web_vpc" });
    try std.testing.expectEqualStrings("web-vpc-1", self.draft.resources.items[0].name.?);
    try std.testing.expectEqualStrings("web", self.draft.resources.items[1].name.?);
}

test "a name that castor has set already counts" {
    var self: Test = try .start();
    defer self.end();
    _ = try self.add("aws.vpc", 0, 0, "vpc-1", "web");
    const managed = try self.add("aws.vpc", 0, 0, "vpc-2", "x");
    managed.leave_out(.managed, "web");
    managed.castor_project = "shop";
    try self.expect(&.{"web_vpc_1"});
    // Another project can have the same name.
    managed.castor_project = "blog";
    self.draft.resources.items[0].name = "web";
    try self.expect(&.{"web_vpc"});
}

test "a resource goes with the one that it needs and that castor cannot look up" {
    var self: Test = try .start();
    defer self.end();
    const table = try self.add("aws.route_table", 1, 0, "rtb-1", "a");
    table.add("vpc", .{ .reference = "vpc-01234567" });
    const route = try self.draft.add(.{ .function = "aws.route", .rank = 2, .region = 0, .id = "rtb-1 0.0.0.0/0" });
    route.add("route_table", .{ .reference = "rtb-1" });
    const attachment = try self.draft.add(.{ .function = "aws.vpc_gateway_attachment", .rank = 2, .region = 0, .id = "igw-1 vpc-01234567", .changes_references = true });
    attachment.add("vpc", .{ .reference = "vpc-01234567" });
    const vpc = try self.add("aws.vpc", 0, 0, "vpc-01234567", "a");
    vpc.leave_out(.default_vpc, "");
    try self.expect(&.{ "a_route_table", "" });
    try std.testing.expectEqualStrings("vpc_01234567", self.draft.find_lookup("vpc-01234567").?.variable);
    try std.testing.expectEqualStrings("vpc-01234567", attachment.left_out.?.detail);
    self.draft.unknown_ids.appendAssumeCapacity("vpc-01234567");
    try self.expect(&.{});
    try std.testing.expectEqual(0, self.draft.lookups.items.len);
    try std.testing.expectEqualStrings("rtb-1", route.left_out.?.detail);
    count_dependents(&self.draft);
    try std.testing.expectEqual(3, vpc.dependents);
}

test "a group comes after the groups that it names, and a cycle is left out" {
    var self: Test = try .start();
    defer self.end();
    for ([_][2][]const u8{ .{ "sg-a", "sg-b" }, .{ "sg-b", "sg-c" }, .{ "sg-d", "sg-e" }, .{ "sg-e", "sg-d" }, .{ "sg-c", "" } }) |one| {
        const group = try self.add("aws.security_group", 0, 0, one[0], one[0]);
        if (one[1].len > 0) group.add("ingress", .{ .reference = one[1] });
    }
    try self.expect(&.{ "sg_c", "sg_b", "sg_a" });
    try std.testing.expectEqual(.cycle, self.draft.resources.items[2].left_out.?.reason);
}

test "the first of two groups with a fixed name stays" {
    var self: Test = try .start();
    defer self.end();
    for ([_][]const u8{ "sg-2", "sg-1" }) |id| (try self.add("aws.security_group", 0, 0, id, "web")).has_fixed_name = true;
    try self.expect(&.{"web_security_group"});
    try std.testing.expectEqualStrings("sg-1", self.draft.resources.items[0].left_out.?.detail);
}

test "a group gets its name back when the group that took it cannot be in the code" {
    for ([_]bool{ false, true }) |is_cycle| {
        var self: Test = try .start();
        defer self.end();
        for ([_][]const u8{ "sg-1", "sg-2" }) |id| (try self.add("aws.security_group", 0, 0, id, "web")).has_fixed_name = true;
        const first = &self.draft.resources.items[0];
        if (is_cycle) {
            first.add("ingress", .{ .reference = "sg-3" });
            (try self.add("aws.security_group", 0, 0, "sg-3", "other")).add("ingress", .{ .reference = "sg-1" });
        } else {
            try self.expect(&.{"web_security_group"});
            first.leave_out(.refused, "");
        }
        try self.expect(&.{"web_security_group"});
        try std.testing.expectEqual(null, self.draft.resources.items[1].left_out);
    }
}

test "a variable hides no function" {
    var self: Test = try .start();
    defer self.end();
    _ = try self.add("aws.subnet", 0, 0, "subnet-1", "cidr");
    try self.expect(&.{"cidr_subnet_us_east_1"});
}

test "the variables of many runs take the memory of one" {
    var self: Test = try .start();
    defer self.end();
    _ = try self.add("aws.vpc", 0, 0, "vpc-1", "web");
    try self.expect(&.{"web_vpc"});
    const lens = .{ self.resolver.texts.items.len, self.draft.texts.items.len };
    try self.expect(&.{"web_vpc"});
    try std.testing.expectEqual(lens, .{ self.resolver.texts.items.len, self.draft.texts.items.len });
}
