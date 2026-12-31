//! The accounts and the regions of the resources. castor makes neither: a file only names them.
const std = @import("std");
const alondra = @import("alondra");
const aws_region = @import("aws").region;
const dique = @import("dique");
const limits = @import("../limits.zig");
const resource_list = @import("resource_list.zig");
const scope_module = @import("scope.zig");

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

    pub const rules = .{
        // The same limit as the names that become tags.
        .name = scope_module.tag_name_rule,
        .id = Rule{ .format = .{ .is_valid = is_account_id, .description = "an ID of 12 digits" } },
    };
};

pub const Region = struct {
    account: Handle(Account),
    name: []const u8,

    pub const rules = .{ .name = Rule.custom };
};

pub fn declare_account(resources: *ResourceList, evaluator: *Evaluator, account: Account) Error!Handle(Account) {
    const scope: Scope = .{ .evaluator = evaluator, .resources = resources, .mistake = &resources.mistake, .function = "aws_account" };
    try dique.check(scope, account);
    for (resources.accounts.items, 0..) |known, index| {
        const has_same_name = std.mem.eql(u8, known.name, account.name);
        const has_same_id = std.mem.eql(u8, known.id, account.id);
        if (has_same_name and has_same_id) return .{ .index = @intCast(index) };
        if (has_same_name or has_same_id) return scope.fail("the account {s} has the name {s} already", .{ known.id, known.name });
    }
    if (resources.accounts.items.len == limits.accounts_max) return scope.fail("the files name more than {d} accounts", .{limits.accounts_max});
    resources.accounts.appendAssumeCapacity(account);
    return .{ .index = @intCast(resources.accounts.items.len - 1) };
}

/// A second call for the same region returns the first handle, so that each file can name the regions that it needs.
pub fn declare_region(resources: *ResourceList, evaluator: *Evaluator, region: Region) Error!Handle(Region) {
    const scope: Scope = .{ .evaluator = evaluator, .resources = resources, .mistake = &resources.mistake, .function = "aws_region" };
    const partition = (aws_region.find(region.name) orelse return scope.refuse("name", "\"{s}\" is not a region that castor knows, such as us-east-1", .{region.name})).partition;
    for (resources.regions.items, 0..) |known, index| {
        if (known.account.index == region.account.index and std.mem.eql(u8, known.name, region.name)) return .{ .index = @intCast(index) };
        if (known.account.index != region.account.index or aws_region.find(known.name).?.partition == partition) continue;
        return scope.refuse("name", "no account has both {s} and {s}, which are in two partitions of AWS", .{ known.name, region.name });
    }
    if (resources.regions.items.len == limits.regions_max) return scope.fail("the files name more than {d} regions", .{limits.regions_max});
    resources.regions.appendAssumeCapacity(region);
    return .{ .index = @intCast(resources.regions.items.len - 1) };
}

pub fn is_account_id(text: []const u8) bool {
    return text.len == account_id_digits and text_module.has_only(text, std.ascii.isDigit, "");
}
