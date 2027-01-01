//! Writes the Starlark code for resources that exist at the provider, so that castor can manage them.
//!
//! `run` finds the resources, and writes the code in memory. It then runs that code with all the checks of castor, and compares
//! it with the provider. A resource that a check refuses is left out, and the rest starts again. So the first apply of
//! the code changes nothing but the tag of castor.
const std = @import("std");
const adoption_reader = @import("../resources/aws/adoption_reader.zig");
const checks = @import("../resources/aws/checks.zig");
const comparison_module = @import("../resources/aws/comparison.zig");
const DataSourceReader = @import("../resources/aws/data_source_reader.zig").DataSourceReader;
const draft_module = @import("draft.zig");
const limits = @import("../limits.zig");
const resolve = @import("resolve.zig");
const source_module = @import("source.zig");

const Allocator = std.mem.Allocator;
const Comparison = comparison_module.Comparison;
const Configuration = @import("../configuration.zig").Configuration;
const Draft = draft_module.Draft;
const Lookup = draft_module.Lookup;
const Resource = draft_module.Resource;

pub const Account = source_module.Account;
pub const Reason = draft_module.Reason;
pub const Region = draft_module.Region;

/// The name of the code in the positions of failures.
const file_name = "adopted.star";

pub const Options = struct {
    find: adoption_reader.Options = .{},
    /// The ID of the account. Null takes the owner of the resources.
    account_id: ?[]const u8 = null,
    /// The name of the account in the code. Null takes its ID.
    account_name: ?[]const u8 = null,
};

/// The setting that keeps castor from giving the code.
pub const Mismatch = struct {
    resource: *const Resource,
    /// The name of the parameter, or null when the provider does not have the resource any more.
    field: ?[]const u8,
};

/// One run of `castor adopt`. It must not move after `init`.
pub const Adopter = struct {
    draft: Draft,
    account: Account,
    /// Whether the options do not give the account. castor then takes the owner of the resources, which can be another account
    /// that shares them with this one.
    is_account_of_owner: bool,
    /// The code, after `run`. Empty when no resource can be in it.
    source: []const u8,
    /// The ID that no region has, after `error.UnknownId`.
    unknown_id: []const u8,
    /// The owners of the resources, after `error.SeveralAccounts`.
    owners: [2][]const u8,
    /// The action that the policy of the account must allow, after `error.MissingPermission`.
    missing_permission: []const u8,
    /// What differs, after `error.ChangedAtProvider`.
    mismatch: ?Mismatch,
    configuration: Configuration,
    comparison: Comparison,
    resolver: resolve.Resolver,
    /// What the provider has for the lookups.
    data_sources: DataSourceReader,
    reader_memory: adoption_reader.Memory,
    /// Holds the code before the format.
    plain_source: []u8,
    formatted_source: []u8,

    pub fn init(adopter: *Adopter, gpa: Allocator) Allocator.Error!void {
        adopter.draft = try .init(gpa);
        errdefer adopter.draft.deinit(gpa);
        adopter.comparison = try .init(gpa);
        errdefer adopter.comparison.deinit(gpa);
        adopter.resolver = try .init(gpa);
        errdefer adopter.resolver.deinit(gpa);
        adopter.data_sources = try .init(gpa);
        errdefer adopter.data_sources.deinit(gpa);
        adopter.reader_memory = try .init(gpa);
        errdefer adopter.reader_memory.deinit(gpa);
        adopter.plain_source = try gpa.alloc(u8, limits.source_bytes_max);
        errdefer gpa.free(adopter.plain_source);
        adopter.formatted_source = try gpa.alloc(u8, limits.source_bytes_max);
        errdefer gpa.free(adopter.formatted_source);
        try adopter.configuration.init(gpa, .{});
        adopter.account = .{ .name = "", .id = "" };
        adopter.is_account_of_owner = false;
        adopter.source = "";
        adopter.unknown_id = "";
        adopter.owners = .{ "", "" };
        adopter.missing_permission = "";
        adopter.mismatch = null;
    }

    pub fn deinit(adopter: *Adopter, gpa: Allocator) void {
        adopter.configuration.deinit(gpa);
        gpa.free(adopter.formatted_source);
        gpa.free(adopter.plain_source);
        adopter.reader_memory.deinit(gpa);
        adopter.data_sources.deinit(gpa);
        adopter.resolver.deinit(gpa);
        adopter.comparison.deinit(gpa);
        adopter.draft.deinit(gpa);
        adopter.* = undefined;
    }

    /// Finds the resources, and fills `draft` and `source`. Call it once. adoption_reader.zig says what `client` needs. The
    /// errors that are not those of the client:
    ///
    /// - `UnknownId`: no region has a resource that the options name.
    /// - `UnknownAccount`: no answer names an owner, and the options do not give the account.
    /// - `SeveralAccounts`: the resources have several owners, and the options do not give the account.
    /// - `MissingPermission`: the policy of the account does not allow a lookup.
    /// - `SourceTooLong`: the code would be longer than `limits.source_bytes_max`.
    /// - `ChangedAtProvider`: the provider has another value than castor read before.
    /// - `RefusedFile`: castor refuses the code, and no line of a resource is wrong. `configuration` has the failure.
    pub fn run(adopter: *Adopter, client: anytype, options: Options) !void {
        const draft = &adopter.draft;
        defer resolve.count_dependents(draft);
        try adoption_reader.read(draft, &adopter.reader_memory, &adopter.comparison, client, options.find);
        try adopter.check_ids(options.find.vpc_ids);
        try adopter.check_ids(options.find.ids);
        if (draft.resources.items.len == 0) return;
        const account_id = options.account_id orelse try adopter.find_account();
        adopter.is_account_of_owner = options.account_id == null;
        adopter.account = .{ .id = account_id, .name = options.account_name orelse account_id };
        adopter.leave_out_others(account_id);
        // Each round before the last one leaves out a resource, or a lookup.
        for (0..draft.resources.items.len + limits.adopt_lookups_max + 1) |_| {
            try adopter.resolver.run(draft);
            if (draft.order.items.len == 0) return;
            const text = try adopter.prove(client) orelse continue;
            return adopter.format(text);
        }
        unreachable;
    }

    /// Sets `source` to the text in the format of `castor fmt`.
    fn format(adopter: *Adopter, text: []const u8) error{ SourceTooLong, RefusedFile }!void {
        adopter.configuration.reset();
        var formatted: std.Io.Writer = .fixed(adopter.formatted_source);
        adopter.configuration.evaluator.format_source(file_name, text, &formatted) catch |err| return if (err == error.WriteFailed) error.SourceTooLong else error.RefusedFile;
        adopter.source = formatted.buffered();
    }

    fn check_ids(adopter: *Adopter, ids: []const []const u8) error{UnknownId}!void {
        for (ids) |id| {
            if (adopter.draft.find(id) != null) continue;
            adopter.unknown_id = id;
            return error.UnknownId;
        }
    }

    /// Leaves out what belongs to another account, such as a subnet that it shares.
    fn leave_out_others(adopter: *Adopter, account_id: []const u8) void {
        for (adopter.draft.resources.items) |*resource| {
            const owner = resource.owner orelse continue;
            if (!std.mem.eql(u8, owner, account_id)) resource.leave_out(.other_account, owner);
        }
    }

    /// The one owner of the resources.
    fn find_account(adopter: *Adopter) error{ UnknownAccount, SeveralAccounts }![]const u8 {
        var account: ?[]const u8 = null;
        for (adopter.draft.resources.items) |*resource| {
            const owner = resource.owner orelse continue;
            const first = account orelse owner;
            account = first;
            if (std.mem.eql(u8, first, owner)) continue;
            adopter.owners = .{ first, owner };
            return error.SeveralAccounts;
        }
        return account orelse error.UnknownAccount;
    }

    /// Writes the code, runs it, and compares it with the provider. Returns null after it has left out one more resource.
    fn prove(adopter: *Adopter, client: anytype) !?[]const u8 {
        var writer: std.Io.Writer = .fixed(adopter.plain_source);
        source_module.write(&adopter.draft, adopter.account, &writer) catch return error.SourceTooLong;
        const text = writer.buffered();
        adopter.configuration.reset();
        if (!try adopter.run_code(text)) return null;
        if (adopter.draft.lookups.items.len > 0) {
            if (!try adopter.read_lookups(client)) return null;
            adopter.configuration.reset_with_answers(adopter.data_sources.answers.items);
            if (!try adopter.run_code(text)) return null;
        }
        adopter.comparison.clear();
        adopter.comparison.run(&adopter.configuration.resources, client) catch |err| {
            if (adopter.comparison.refused_adoption) |refused| try adopter.leave_out_refused(refused) else if (adopter.comparison.same_name) |same_name| try adopter.leave_out_same_name(same_name) else return err;
            return null;
        };
        try adopter.check_same();
        return text;
    }

    /// Runs the code. Returns false after it has left out the resource that a check refuses.
    fn run_code(adopter: *Adopter, text: []const u8) !bool {
        adopter.configuration.run(file_name, text) catch {
            const failure = &adopter.configuration.evaluator.failure;
            const resource = adopter.resource_at(failure.position.line) orelse return error.RefusedFile;
            resource.leave_out(.refused, try adopter.draft.copy(failure.message()));
            return false;
        };
        return true;
    }

    /// Reads what the code looks up. Returns false after it has left out what the lookups cannot give.
    fn read_lookups(adopter: *Adopter, client: anytype) !bool {
        const reader = &adopter.data_sources;
        const resources = &adopter.configuration.resources;
        reader.clear();
        try reader.read(resources, client);
        for (reader.problems.items) |problem| {
            const line = resources.providers.aws.data_sources.items[problem.data_source].trace.call(0).position.line;
            const lookup = adopter.lookup_at(line).?;
            switch (problem.reason) {
                .no_permission => |action| {
                    adopter.missing_permission = action;
                    return error.MissingPermission;
                },
                .declared => |name| adopter.leave_out_declared(lookup, name),
                .no_match, .no_vpc => adopter.draft.unknown_ids.appendBounded(lookup.id) catch return error.TooManyResults,
                // The code gives only the ID, and AWS has one resource with it.
                .several_matches, .other_value => return error.IncompleteAnswer,
            }
        }
        return reader.problems.items.len == 0;
    }

    fn lookup_at(adopter: *const Adopter, line: u32) ?*const Lookup {
        for (adopter.draft.lookups.items) |*lookup| {
            if (lookup.line == line) return lookup;
        }
        return null;
    }

    /// Leaves out the resource whose name the looked up one has in its tag `castor:name`.
    fn leave_out_declared(adopter: *Adopter, lookup: *const Lookup, name: []const u8) void {
        for (adopter.draft.order.items) |index| {
            const resource = &adopter.draft.resources.items[index];
            const has_type = std.mem.eql(u8, adoption_reader.data_source_of(resource.id) orelse continue, lookup.function);
            if (has_type and resource.region == lookup.region and std.mem.eql(u8, resource.name.?, name)) return resource.leave_out(.same_name, lookup.id);
        }
        unreachable;
    }

    /// The resource with this line of the code.
    fn resource_at(adopter: *const Adopter, line: u32) ?*Resource {
        for (adopter.draft.order.items) |index| {
            const resource = &adopter.draft.resources.items[index];
            if (resource.line == line or resource.adopt_line == line) return resource;
        }
        return null;
    }

    fn leave_out_refused(adopter: *Adopter, refused: Comparison.RefusedAdoption) !void {
        const adoption = adopter.configuration.resources.adoptions.items[refused.index];
        const resource = adopter.resource_at(adoption.trace.call(0).position.line).?;
        switch (refused.reason) {
            .other_name => |name| resource.leave_out(.managed, try adopter.draft.copy(name)),
            .other_id => |id| resource.leave_out(.same_name, try adopter.draft.copy(id)),
            .no_resource => return adopter.report_change(resource, null),
        }
    }

    /// Leaves out a resource whose name others have at the provider, outside the part that castor searched.
    fn leave_out_same_name(adopter: *Adopter, same_name: Comparison.SameName) !void {
        const entry = &adopter.configuration.resources.entries.items[same_name.index];
        const resource = adopter.resource_at(entry.trace.call(0).position.line).?;
        const other = same_name.ids[@intFromBool(std.mem.eql(u8, same_name.ids[0], resource.id))];
        resource.leave_out(.same_name, try adopter.draft.copy(other));
    }

    /// Checks that the provider has each resource as the code declares it, but for the tag of castor.
    fn check_same(adopter: *Adopter) error{ChangedAtProvider}!void {
        for (adopter.configuration.resources.entries.items, adopter.comparison.states.items) |*entry, state| {
            const resource = adopter.resource_at(entry.trace.call(0).position.line).?;
            if (state != .found) return adopter.report_change(resource, null);
            for (state.found.differences) |difference| {
                if (!std.mem.eql(u8, difference.field, checks.castor_name_tag)) return adopter.report_change(resource, difference.field);
            }
        }
    }

    fn report_change(adopter: *Adopter, resource: *const Resource, field: ?[]const u8) error{ChangedAtProvider} {
        adopter.mismatch = .{ .resource = resource, .field = field };
        return error.ChangedAtProvider;
    }
};

test {
    _ = @import("draft.zig");
    _ = @import("report.zig");
    _ = @import("resolve.zig");
    _ = @import("source.zig");
}
