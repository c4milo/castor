//! The accounts and the regions of the resources. castor makes neither: a file only names them.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const checks = @import("checks.zig");
const dique = @import("dique");
const limits = @import("../../limits.zig");
const resource_list = @import("../resource_list.zig");
const scope_module = @import("../scope.zig");

const Allocator = std.mem.Allocator;
const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const ResourceList = resource_list.ResourceList;
const Rule = dique.Rule;
const Scope = scope_module.Scope;
const text_module = dique.text;

const account_id_digits = 12;

pub const Account = struct {
    /// What the files and the messages call the account. AWS does not know it.
    name: []const u8,
    id: []const u8,
    /// The role that castor assumes in the account, with its path before it, such as `deploy/castor`. Null when castor uses
    /// the credentials that it starts with.
    role_name: ?[]const u8 = null,

    pub const rules = .{
        // The same limit as the names that become tags.
        .name = checks.tag_name_rule,
        .id = Rule{ .format = .{ .is_valid = is_account_id, .description = "an ID of 12 digits" } },
        .role_name = Rule{ .format = .{ .is_valid = is_role_name, .description = "the name of a role, such as castor, or deploy/castor for one with the path /deploy/" } },
    };
};

pub const Region = struct {
    account: Handle(Account),
    name: []const u8,

    pub const rules = .{ .name = Rule.custom };
};

/// The accounts and the regions that the files name. The index of a handle is a position in one of the lists.
pub const Locations = struct {
    accounts: std.ArrayList(Account),
    regions: std.ArrayList(Region),

    pub const types = [_]type{ Account, Region };

    pub fn init(gpa: Allocator) Allocator.Error!Locations {
        var accounts: std.ArrayList(Account) = try .initCapacity(gpa, limits.accounts_max);
        errdefer accounts.deinit(gpa);
        return .{ .accounts = accounts, .regions = try .initCapacity(gpa, limits.regions_max) };
    }

    pub fn deinit(locations: *Locations, gpa: Allocator) void {
        locations.accounts.deinit(gpa);
        locations.regions.deinit(gpa);
        locations.* = undefined;
    }

    pub fn clear(locations: *Locations) void {
        locations.accounts.clearRetainingCapacity();
        locations.regions.clearRetainingCapacity();
    }

    pub fn get(locations: *const Locations, comptime Type: type, index: u32) Type {
        return if (Type == Account) locations.accounts.items[index] else locations.regions.items[index];
    }
};

/// The account and the region of a resource. The resources of IAM and Route 53 have no region.
pub const Location = struct {
    account: Handle(Account),
    region: ?Handle(Region) = null,
};

pub fn of(resources: *const ResourceList, declared: anytype) Location {
    const Type = @TypeOf(declared);
    if (@hasField(Type, "region")) return .{ .account = resources.get(declared.region).account, .region = declared.region };
    if (@hasField(Type, "account")) return .{ .account = declared.account };
    if (@hasDecl(Type, "parents")) {
        inline for (Type.parents) |name| {
            if (@field(declared, name)) |handle| return of(resources, resources.get(handle));
        }
        // The check of the type refuses a resource without a parent.
        unreachable;
    }
    return of(resources, resources.parent_of(declared));
}

/// The name of the region of a resource. It is only for a type that has a region.
pub fn region_name_of(scope: Scope, declared: anytype) []const u8 {
    return scope.resources.get(of(scope.resources, declared).region.?).name;
}

/// The partition of AWS that has the account, as its regions say. castor takes `aws` for an account without a region.
pub fn partition_of(resources: *const ResourceList, account: Handle(Account)) aws_region.Partition {
    for (resources.providers.aws.regions.items) |region| {
        if (region.account.index == account.index) return aws_region.find(region.name).?.partition;
    }
    return .aws;
}

pub fn declare_account(resources: *ResourceList, evaluator: *Evaluator, account: Account) Error!Handle(Account) {
    const scope: Scope = .init(resources, evaluator, "aws_account");
    try dique.check(scope, account);
    for (resources.providers.aws.accounts.items, 0..) |known, index| {
        const has_same_name = std.mem.eql(u8, known.name, account.name);
        const has_same_id = std.mem.eql(u8, known.id, account.id);
        if (has_same_name and has_same_id) {
            if (!std.mem.eql(u8, known.role_name orelse "", account.role_name orelse "")) return scope.refuse("role_name", "another call gives the account {s} {s}", .{ known.name, known.role_name orelse "no role" });
            return .{ .index = @intCast(index) };
        }
        if (has_same_name or has_same_id) return scope.fail("the account {s} has the name {s} already", .{ known.id, known.name });
    }
    if (resources.providers.aws.accounts.items.len == limits.accounts_max) return scope.fail("the files name more than {d} accounts", .{limits.accounts_max});
    resources.providers.aws.accounts.appendAssumeCapacity(account);
    return .{ .index = @intCast(resources.providers.aws.accounts.items.len - 1) };
}

/// A second call for the same region returns the first handle, so that each file can name the regions that it needs.
pub fn declare_region(resources: *ResourceList, evaluator: *Evaluator, region: Region) Error!Handle(Region) {
    const scope: Scope = .init(resources, evaluator, "aws_region");
    const partition = (aws_region.find(region.name) orelse return scope.refuse("name", "\"{s}\" is not a region that castor knows, such as us-east-1", .{region.name})).partition;
    for (resources.providers.aws.regions.items, 0..) |known, index| {
        if (known.account.index == region.account.index and std.mem.eql(u8, known.name, region.name)) return .{ .index = @intCast(index) };
        if (known.account.index != region.account.index or aws_region.find(known.name).?.partition == partition) continue;
        return scope.refuse("name", "no account has both {s} and {s}, which are in two partitions of AWS", .{ known.name, region.name });
    }
    if (resources.providers.aws.regions.items.len == limits.regions_max) return scope.fail("the files name more than {d} regions", .{limits.regions_max});
    resources.providers.aws.regions.appendAssumeCapacity(region);
    return .{ .index = @intCast(resources.providers.aws.regions.items.len - 1) };
}

/// Whether the text is the name of a role, after its path without the first slash. An ARN is another text.
fn is_role_name(text: []const u8) bool {
    if (std.mem.startsWith(u8, text, "arn:")) return false;
    const name_start = if (std.mem.findScalarLast(u8, text, '/')) |slash| slash + 1 else 0;
    const name = text[name_start..];
    if (name.len == 0 or name.len > limits.role_name_characters_max or !text_module.has_only(name, std.ascii.isAlphanumeric, checks.iam_name_characters)) return false;
    // AWS counts the first slash of the path too.
    const path = text[0..name_start];
    return path.len < limits.iam_path_characters_max and (path.len == 0 or path[0] != '/') and text_module.has_only(path, std.ascii.isGraphical, "");
}

pub fn is_account_id(text: []const u8) bool {
    return text.len == account_id_digits and text_module.has_only(text, std.ascii.isDigit, "");
}
