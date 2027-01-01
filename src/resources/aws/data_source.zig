//! Data sources: resources that the files use and do not declare. castor only reads them.
//!
//! castor runs the files twice. In the first run, it knows of a data source only what the file says. Then
//! data_source_reader.zig reads the data sources, and the second run has the answers. A file sees no difference between the
//! runs, so both make the same calls in the same order: a file gets no clock and no random number, it cannot read the values of
//! a data source, and each call gives the same handle in both runs. `resolve` finds the handles that stand for one resource.
//! Only a person who changes the files of an image between the runs can make a difference, and `next_answer` refuses that.
const std = @import("std");
const alondra = @import("alondra");
const checks = @import("checks.zig");
const data_source_checks = @import("data_source_checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const location = @import("location.zig");
const network = @import("network.zig");
const resource_list = @import("../resource_list.zig");
const scope_module = @import("../scope.zig");
const SecurityGroup = @import("security_group.zig").SecurityGroup;

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const Region = location.Region;
const ResourceList = resource_list.ResourceList;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const Tags = scope_module.Tags;
const Vpc = network.Vpc;

/// What castor knows of a VPC. Null is a value that it did not read yet. A VPC that the files declare has every value.
pub const KnownVpc = struct {
    /// For a data source, what a message calls it: its ID, or what selects it.
    name: []const u8,
    region: Handle(Region),
    cidr_block: ?[]const u8,
    enable_dns_support: ?bool,
    enable_dns_hostnames: ?bool,
};

/// What castor knows of a subnet, as `KnownVpc` says.
pub const KnownSubnet = struct {
    name: []const u8,
    vpc: Handle(Vpc),
    cidr_block: ?[]const u8,
    availability_zone: ?[]const u8,

    pub const parent = "vpc";
};

/// What castor knows of a security group, as `KnownVpc` says.
pub const KnownSecurityGroup = struct {
    name: []const u8,
    vpc: Handle(Vpc),

    pub const parent = "vpc";
};

/// What the files say about a data source, or what AWS has.
pub const Known = union(enum) {
    vpc: KnownVpc,
    subnet: KnownSubnet,
    security_group: KnownSecurityGroup,

    /// The function that names it, such as `aws.data.vpc`.
    pub fn function(known: Known) []const u8 {
        return switch (known) {
            inline else => |_, tag| "aws.data." ++ @tagName(tag),
        };
    }

    /// What AWS calls the type.
    pub fn noun(known: Known) []const u8 {
        return switch (known) {
            .vpc => "VPC",
            .subnet => "subnet",
            .security_group => "security group",
        };
    }

    pub fn name(known: Known) []const u8 {
        return switch (known) {
            inline else => |value| value.name,
        };
    }
};

/// How a file says which resource it means.
pub const Selector = union(enum) {
    id: []const u8,
    /// The resource has each of these tags, with exactly this value.
    tags: Tags,
    /// The VPC of the subnet or the security group at this position in the list. No file names it.
    vpc_of: u32,
};

/// The IPv6 blocks of a VPC.
pub const Ipv6Blocks = enum {
    none,
    /// One block of the size /56. The index of a subnet's block counts in it.
    one_56,
    other,
};

/// What AWS has for a data source. The texts belong to the caller of `read`.
pub const Answer = struct {
    /// The type and the region of the data source that this is for.
    type: std.meta.Tag(Known),
    region: Handle(Region),
    id: []const u8,
    /// The account that owns it, when AWS says so. Another account can share a VPC.
    owner_id: ?[]const u8 = null,
    /// The name in the files, for a resource of their project.
    castor_name: ?[]const u8 = null,
    cidr_block: ?[]const u8 = null,
    /// The IPv4 blocks of a VPC, with the first one.
    cidr_blocks: []const []const u8 = &.{},
    ipv6: Ipv6Blocks = .none,
    /// Null when no check needs them, because each takes a request of its own.
    enable_dns_support: ?bool = null,
    enable_dns_hostnames: ?bool = null,
    availability_zone: ?[]const u8 = null,
    vpc_id: ?[]const u8 = null,
};

pub const DataSource = struct {
    selector: Selector,
    region: Handle(Region),
    known: Known,
    /// Null until castor has read it.
    answer: ?*const Answer,
    /// The calls that name it. The innermost is the first.
    trace: alondra.StackTrace,
};

pub const VpcArguments = struct {
    region: Handle(Region),
    id: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,
    cidr_block: ?[]const u8 = null,

    pub const rules = .{ .id = id_rule("vpc-"), .cidr_block = Rule.custom };
};

pub const SubnetArguments = struct {
    region: Handle(Region),
    id: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,
    vpc: ?Handle(Vpc) = null,
    cidr_block: ?[]const u8 = null,
    availability_zone: ?[]const u8 = null,

    pub const rules = .{ .id = id_rule("subnet-"), .cidr_block = Rule.custom, .availability_zone = Rule.custom };
};

pub const SecurityGroupArguments = struct {
    region: Handle(Region),
    id: ?[]const u8 = null,
    tags: Tags = scope_module.no_tags,
    vpc: ?Handle(Vpc) = null,

    pub const rules = .{ .id = id_rule("sg-") };
};

fn id_rule(comptime prefix: []const u8) Rule {
    const Id = struct {
        fn is_valid(text: []const u8) bool {
            return checks.is_id(text, prefix);
        }
    };
    return .{ .format = .{ .is_valid = Id.is_valid, .description = "an ID such as " ++ prefix ++ "0123456789abcdef0" } };
}

/// The functions of the module `aws.data`.
pub const functions = .{ .vpc = find_vpc, .subnet = find_subnet, .security_group = find_security_group };

fn find_vpc(resources: *ResourceList, evaluator: *Evaluator, given: VpcArguments) Error!Handle(Vpc) {
    const scope = Scope.init(resources, evaluator, "aws.data.vpc");
    const selector = try check_arguments(scope, given);
    if (given.cidr_block) |text| _ = try network.check_vpc_block(scope, text);
    return add_vpc(resources, scope, given.region, selector, given.cidr_block);
}

fn find_subnet(resources: *ResourceList, evaluator: *Evaluator, given: SubnetArguments) Error!Handle(network.Subnet) {
    const scope = Scope.init(resources, evaluator, "aws.data.subnet");
    const selector = try check_arguments(scope, given);
    if (given.cidr_block) |text| _ = try checks.check_network_block(scope, "cidr_block", text);
    if (given.availability_zone) |zone| try checks.check_zone(scope, given, zone);
    return add_subnet_or_group(network.Subnet, resources, scope, given, selector);
}

fn find_security_group(resources: *ResourceList, evaluator: *Evaluator, given: SecurityGroupArguments) Error!Handle(SecurityGroup) {
    const scope = Scope.init(resources, evaluator, "aws.data.security_group");
    const selector = try check_arguments(scope, given);
    return add_subnet_or_group(SecurityGroup, resources, scope, given, selector);
}

fn check_arguments(scope: Scope, given: anytype) Error!Selector {
    try dique.check(scope, given);
    if ((given.id == null) == (given.tags.entries.len == 0)) return scope.fail_with_help("Give id, or tags with at least one tag", "the call needs exactly one of id and tags", .{});
    if (@hasField(@TypeOf(given), "vpc")) if (given.vpc) |vpc| try check_vpc(scope, given.region, vpc);
    if (given.id) |id| return .{ .id = id };
    if (given.tags.entries.len > limits.data_source_tags_max) return scope.refuse("tags", "{d} tags are more than {d}", .{ given.tags.entries.len, limits.data_source_tags_max });
    for (given.tags.entries) |tag| try checks.check_tag_text(scope, "tags", tag);
    return .{ .tags = given.tags };
}

fn check_vpc(scope: Scope, region: Handle(Region), vpc: Handle(Vpc)) Error!void {
    const source = find(scope.resources, vpc) orelse return scope.refuse("vpc", "the files declare the VPC {s}, and vpc takes only the result of aws.data.vpc. Leave out vpc, and castor reads it", .{scope.resources.get(vpc).name});
    if (source.region.index == region.index) return;
    const theirs = scope.resources.get(source.region);
    const ours = scope.resources.get(region);
    scope.mistake.help.print("Use the same region for both calls", .{});
    return scope.refuse("vpc", "the VPC {s} is in {s} of the account {s}, and the call is for {s} of the account {s}", .{ source.known.name(), theirs.name, scope.resources.get(theirs.account).name, ours.name, scope.resources.get(ours.account).name });
}

fn add_vpc(resources: *ResourceList, scope: Scope, region: Handle(Region), selector: Selector, cidr_block: ?[]const u8) Error!Handle(Vpc) {
    const answer = try next_answer(scope, .vpc, region);
    const known: KnownVpc = if (answer) |found| .{
        .name = found.id,
        .region = region,
        .cidr_block = found.cidr_block,
        .enable_dns_support = found.enable_dns_support,
        .enable_dns_hostnames = found.enable_dns_hostnames,
    } else .{ .name = try name_of(scope, selector), .region = region, .cidr_block = cidr_block, .enable_dns_support = null, .enable_dns_hostnames = null };
    return .{ .index = try add(resources, scope, .{ .selector = selector, .region = region, .known = .{ .vpc = known }, .answer = answer, .trace = try scope.evaluator.capture_trace() }) };
}

/// Adds a subnet or a security group. When the file does not say its VPC, this adds the VPC too.
fn add_subnet_or_group(comptime Type: type, resources: *ResourceList, scope: Scope, given: anytype, selector: Selector) Error!Handle(Type) {
    const tag: std.meta.Tag(Known) = comptime if (Type == network.Subnet) .subnet else .security_group;
    const answer = try next_answer(scope, tag, given.region);
    const position: u32 = @intCast(resources.providers.aws.data_sources.items.len);
    // `add_vpc` needs the position of this one, so the VPC comes after it.
    const placeholder: Handle(Vpc) = .{ .index = resource_list.first_data_source };
    const known = try known_of(tag, scope, given, selector, answer, given.vpc orelse placeholder);
    const index = try add(resources, scope, .{ .selector = selector, .region = given.region, .known = known, .answer = answer, .trace = try scope.evaluator.capture_trace() });
    const vpc = given.vpc orelse try add_vpc(resources, scope, given.region, .{ .vpc_of = position }, null);
    const added = &@field(resources.providers.aws.data_sources.items[position].known, @tagName(tag));
    added.vpc = first_handle(resources, vpc);
    if (tag == .subnet) try data_source_checks.check_read_subnet(scope, position);
    return .{ .index = index };
}

/// What castor knows of a subnet or a security group: the values of AWS, or before the read those of the file.
fn known_of(comptime tag: std.meta.Tag(Known), scope: Scope, given: anytype, selector: Selector, answer: ?*const Answer, vpc: Handle(Vpc)) Error!Known {
    const name = if (answer) |found| found.id else try name_of(scope, selector);
    if (tag == .security_group) return .{ .security_group = .{ .name = name, .vpc = vpc } };
    if (answer) |found| return .{ .subnet = .{ .name = name, .vpc = vpc, .cidr_block = found.cidr_block, .availability_zone = found.availability_zone } };
    return .{ .subnet = .{ .name = name, .vpc = vpc, .cidr_block = given.cidr_block, .availability_zone = given.availability_zone } };
}

/// Returns the index for a handle.
fn add(resources: *ResourceList, scope: Scope, source: DataSource) Error!u32 {
    const sources = &resources.providers.aws.data_sources;
    sources.appendBounded(source) catch return scope.fail("the files use more than {d} data sources. The VPC of a subnet or of a security group counts too", .{limits.data_sources_max});
    return @intCast(resource_list.first_data_source + sources.items.len - 1);
}

fn next_answer(scope: Scope, kind: std.meta.Tag(Known), region: Handle(Region)) Error!?*const Answer {
    const locations = &scope.resources.providers.aws;
    const answers = locations.answers orelse return null;
    const position = locations.data_sources.items.len;
    if (position < answers.len and answers[position].type == kind and answers[position].region.index == region.index) return &answers[position];
    // The files can use the digest of an image, and castor reads the image again in the second run.
    return scope.fail_with_help("Run the command again", "a file of an image changed while castor ran, and the files now use other data sources", .{});
}

/// What a message calls a data source before the read, such as `vpc-0a1b2c3d` or `team=network`.
fn name_of(scope: Scope, selector: Selector) Error![]const u8 {
    const tags = switch (selector) {
        .id => |id| return id,
        .tags => |tags| tags,
        .vpc_of => |position| {
            // A message has the words `the VPC` before it.
            const part = scope.resources.providers.aws.data_sources.items[position].known.name();
            return join(scope.evaluator, &.{ "of ", part });
        },
    };
    var text: []const u8 = "";
    for (tags.entries, 0..) |tag, index| text = try join(scope.evaluator, &.{ text, if (index == 0) "" else ", ", tag.key, "=", tag.value });
    return text;
}

fn join(evaluator: *Evaluator, parts: []const []const u8) Error![]const u8 {
    var len: usize = 0;
    for (parts) |part| len += part.len;
    const text = try evaluator.heap.allocate_array(u8, len);
    var start: usize = 0;
    for (parts) |part| {
        @memcpy(text[start..][0..part.len], part);
        start += part.len;
    }
    return text;
}

/// The data source that a handle stands for, or null for a resource that the files declare.
pub fn find(resources: *const ResourceList, handle: anytype) ?*const DataSource {
    const position = position_of(handle) orelse return null;
    return &resources.providers.aws.data_sources.items[position];
}

pub fn position_of(handle: anytype) ?u32 {
    return if (handle.index >= resource_list.first_data_source) handle.index - resource_list.first_data_source else null;
}

/// Whether two handles stand for one VPC. Null when castor needs the read to know.
pub fn is_same_vpc(resources: *const ResourceList, a: Handle(Vpc), b: Handle(Vpc)) ?bool {
    if (a.index == b.index) return true;
    // Another account can share a VPC, so this compares the names and not the handles.
    if (!std.mem.eql(u8, region_name_of(resources, a), region_name_of(resources, b))) return false;
    const a_source = find(resources, a);
    const b_source = find(resources, b);
    if (a_source != null and b_source != null) return std.mem.eql(u8, id_of(a_source.?) orelse return null, id_of(b_source.?) orelse return null);
    const source = a_source orelse b_source orelse return false;
    const answer = source.answer orelse return null;
    return is_declared(resources, source.region, answer, resources.declared(if (a_source == null) a else b));
}

fn region_name_of(resources: *const ResourceList, vpc: Handle(Vpc)) []const u8 {
    return resources.get(resources.get(vpc).region).name;
}

/// The ID, when the file gives it or castor has read it.
pub fn id_of(source: *const DataSource) ?[]const u8 {
    if (source.answer) |answer| return answer.id;
    return if (source.selector == .id) source.selector.id else null;
}

/// Whether castor made the resource of an answer for this declared one.
fn is_declared(resources: *const ResourceList, region: Handle(Region), answer: *const Answer, declared: anytype) bool {
    const name = answer.castor_name orelse return false;
    return resource_list.is_equal(declared.name, name, @TypeOf(declared).key.ignores_case) and location.of(resources, declared).region.?.index == region.index;
}

/// The index of the declared resource that castor made the resource of an answer for.
pub fn find_declared(comptime Type: type, resources: *const ResourceList, region: Handle(Region), answer: *const Answer) ?u32 {
    for (resources.entries.items, 0..) |*entry, index| {
        const declared = entry.as(Type) orelse continue;
        if (is_declared(resources, region, answer, declared)) return @intCast(index);
    }
    return null;
}

/// The first handle that stands for the same resource, so that a check can compare the indices of two handles. A declared
/// resource comes before a data source.
pub fn first_handle(resources: *const ResourceList, handle: anytype) @TypeOf(handle) {
    const source = find(resources, handle) orelse return handle;
    if (source.answer) |answer| if (find_declared(resource_list.Target(@TypeOf(handle)), resources, source.region, answer)) |index| return .{ .index = index };
    const id = id_of(source) orelse return handle;
    for (resources.providers.aws.data_sources.items, resource_list.first_data_source..) |*other, index| {
        // An account that shares a VPC and one that uses it have the same ID. The resources of the file belong to one of them.
        if (other.known != std.meta.activeTag(source.known) or other.region.index != source.region.index) continue;
        if (std.mem.eql(u8, id_of(other) orelse continue, id)) return .{ .index = @intCast(index) };
    }
    unreachable;
}

/// Replaces each handle of a data source in the arguments of a call by the first handle for the same resource. The file
/// keeps its own handles, so that it sees no difference between the two runs.
pub fn resolve(scope: Scope, arguments: anytype) Error!@TypeOf(arguments) {
    if (scope.resources.providers.aws.data_sources.items.len == 0) return arguments;
    return resolve_value(scope, arguments);
}

fn resolve_value(scope: Scope, value: anytype) Error!@TypeOf(value) {
    const Type = @TypeOf(value);
    if (comptime !has_handle(Type)) return value;
    if (comptime is_data_source_handle(Type)) return first_handle(scope.resources, value);
    switch (@typeInfo(Type)) {
        .optional => return try resolve_value(scope, value orelse return null),
        .pointer => |pointer| {
            const resolved = try scope.evaluator.heap.allocate_array(pointer.child, value.len);
            for (value, resolved) |item, *one| one.* = try resolve_value(scope, item);
            return resolved;
        },
        .@"struct" => |info| {
            var resolved = value;
            inline for (info.fields) |field| @field(resolved, field.name) = try resolve_value(scope, @field(value, field.name));
            return resolved;
        },
        else => comptime unreachable,
    }
}

fn is_data_source_handle(comptime Type: type) bool {
    return Type == Handle(Vpc) or Type == Handle(network.Subnet) or Type == Handle(SecurityGroup);
}

/// Whether a value of the type can have the handle of a data source in it.
fn has_handle(comptime Type: type) bool {
    if (is_data_source_handle(Type)) return true;
    return switch (@typeInfo(Type)) {
        .optional => |optional| has_handle(optional.child),
        .pointer => |pointer| pointer.size == .slice and has_handle(pointer.child),
        .@"struct" => |info| for (info.fields) |field| {
            if (has_handle(field.type)) break true;
        } else false,
        else => false,
    };
}

/// The value of a field that a data source can have unread. Null means that castor does not know it. The check of
/// `parameter` then waits for the read, and the output of castor says so.
pub fn value_of(scope: Scope, parameter: ?[]const u8, handle: anytype, comptime field: []const u8) Error!@FieldType(resource_list.Known(resource_list.Target(@TypeOf(handle))), field) {
    if (@field(scope.resources.get(handle), field)) |value| return value;
    const source = find(scope.resources, handle).?;
    // A subnet can have only IPv6.
    if (comptime std.mem.eql(u8, field, "cidr_block")) if (source.answer) |answer| return scope.refuse(parameter, "{s} has no IPv4 block", .{answer.id});
    try scope.leave_unchecked(parameter, position_of(handle).?, field, .after_read);
    return null;
}

/// Records that the check of `parameter` waits until castor knows whether the two VPCs are one.
pub fn wait_for_vpc(scope: Scope, parameter: ?[]const u8, a: Handle(Vpc), b: Handle(Vpc)) Error!void {
    const position = for ([_]Handle(Vpc){ b, a }) |handle| {
        const source = find(scope.resources, handle) orelse continue;
        if (id_of(source) == null) break position_of(handle).?;
    } else position_of(b) orelse position_of(a).?;
    const selector = scope.resources.providers.aws.data_sources.items[position].selector;
    if (selector == .vpc_of) return scope.leave_unchecked(parameter, selector.vpc_of, "vpc", .after_read);
    return scope.leave_unchecked(parameter, position, if (selector == .id) "tags" else "id", .after_read);
}

/// Records that the check of `parameter` waits, when castor has not read the blocks of the VPC.
pub fn wait_for_blocks(scope: Scope, parameter: []const u8, vpc: Handle(Vpc)) Error!void {
    if (blocks_of(scope.resources, vpc) == null) try scope.leave_unchecked(parameter, position_of(vpc).?, "cidr_block", .after_read);
}

/// The IPv4 blocks of a VPC that castor read, from the first one. Empty for a VPC that the files declare, and null before
/// the read, when the VPC can have more blocks than a file says.
pub fn blocks_of(resources: *const ResourceList, vpc: Handle(Vpc)) ?[]const []const u8 {
    const source = find(resources, vpc) orelse return &.{};
    return (source.answer orelse return null).cidr_blocks;
}

/// Depends on `found`, which an earlier call must make in the VPC. When there is none in a VPC that castor only reads, AWS can
/// have it, so this records that castor does not read `needs`. For a VPC of the files, it refuses the parameter.
pub fn need_in_vpc(scope: Scope, vpc: Handle(Vpc), needs: []const u8, found: anytype, parameter: []const u8, comptime format: []const u8, arguments: anytype) Error!void {
    if (found == null) if (position_of(vpc)) |position| return scope.leave_unchecked(parameter, position, needs, .not_read);
    _ = try scope.need(found, parameter, format, arguments);
}

/// Refuses a call that would change a VPC or a subnet that castor only reads. `parameter` has the handle.
pub fn refuse_change(scope: Scope, parameter: []const u8, handle: anytype) Error!void {
    const source = find(scope.resources, handle) orelse return;
    scope.mistake.help.print("Make this change with the tool that manages it", .{});
    return scope.refuse(parameter, "castor only reads the {s} {s}, and this call would change it", .{ source.known.noun(), source.known.name() });
}
