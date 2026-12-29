//! Where the resources lie. castor makes no account and no region: a file only names them.
const std = @import("std");
const alondra = @import("alondra");
const limits = @import("../limits.zig");
const resource_list = @import("resource_list.zig");
const scope_module = @import("scope.zig");

const Error = alondra.Error;
const Evaluator = alondra.Evaluator;
const Handle = alondra.Handle;
const ResourceList = resource_list.ResourceList;
const Scope = scope_module.Scope;

const account_id_digits = 12;

pub const AwsAccount = struct {
    /// What the files and the messages call the account. AWS does not know it.
    name: []const u8,
    id: []const u8,
};

pub const AwsRegion = struct {
    account: Handle(AwsAccount),
    name: []const u8,
};

pub fn declare_account(resources: *ResourceList, evaluator: *Evaluator, account: AwsAccount) Error!Handle(AwsAccount) {
    const scope: Scope = .{ .evaluator = evaluator, .resources = resources, .function = "aws_account" };
    try scope.check_text("name", account.name, limits.tag_value_characters_max);
    if (!is_account_id(account.id)) return scope.refuse("id", "\"{s}\" does not have {d} digits", .{ account.id, account_id_digits });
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
pub fn declare_region(resources: *ResourceList, evaluator: *Evaluator, region: AwsRegion) Error!Handle(AwsRegion) {
    const scope: Scope = .{ .evaluator = evaluator, .resources = resources, .function = "aws_region" };
    if (!is_region_name(region.name)) return scope.refuse("name", "\"{s}\" is not a region such as us-east-1", .{region.name});
    for (resources.regions.items, 0..) |known, index| {
        if (known.account.index == region.account.index and std.mem.eql(u8, known.name, region.name)) return .{ .index = @intCast(index) };
    }
    if (resources.regions.items.len == limits.regions_max) return scope.fail("the files name more than {d} regions", .{limits.regions_max});
    resources.regions.appendAssumeCapacity(region);
    return .{ .index = @intCast(resources.regions.items.len - 1) };
}

fn is_account_id(text: []const u8) bool {
    return text.len == account_id_digits and is_all(text, std.ascii.isDigit);
}

/// Whether the text is at least two words and a number, joined by hyphens. castor keeps no list of the regions,
/// because AWS adds new ones.
fn is_region_name(text: []const u8) bool {
    var parts = std.mem.splitScalar(u8, text, '-');
    var words: usize = 0;
    while (parts.next()) |part| {
        if (parts.peek() == null) return words >= 2 and part.len > 0 and is_all(part, std.ascii.isDigit);
        if (part.len == 0 or !is_all(part, std.ascii.isLower)) return false;
        words += 1;
    }
    return false;
}

fn is_all(text: []const u8, comptime is_wanted: fn (u8) bool) bool {
    for (text) |byte| {
        if (!is_wanted(byte)) return false;
    }
    return true;
}

test "a region has words and a number" {
    for ([_][]const u8{ "us-east-1", "ap-southeast-2", "us-gov-west-1", "mx-central-1" }) |name| try std.testing.expect(is_region_name(name));
    for ([_][]const u8{ "", "us-east", "us-east-1a", "us-east-", "US-EAST-1", "us--1", "us-1", "1" }) |name| try std.testing.expect(!is_region_name(name));
}
