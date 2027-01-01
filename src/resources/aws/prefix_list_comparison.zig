//! Compares the prefix lists of prefix_list.zig, and their entries, with those of AWS.
const std = @import("std");
const aws = @import("aws");
const comparison = @import("comparison.zig");
const prefix_list = @import("prefix_list.zig");

const Comparison = comparison.Comparison;
const Differences = comparison.Differences;
const ec2 = aws.ec2;
const PrefixListEntry = prefix_list.PrefixListEntry;

/// `reader` is the `Reader` of comparison.zig.
pub fn compare(reader: anytype) !void {
    try reader.compare_tagged(PrefixList);
    // The entries need requests of their own, whose answers would replace the page with the lists.
    for (reader.resources.entries.items, reader.comparison.states.items) |entry, *state| {
        const declared = entry.as(prefix_list.PrefixList) orelse continue;
        if (state.* == .found) try compare_entries(reader, declared, &state.found);
    }
}

const PrefixList = struct {
    pub const Declared = prefix_list.PrefixList;
    pub const Describe = ec2.DescribeManagedPrefixLists;
    pub const has_tag_filter = false;
    pub const list = "prefix_lists";
    pub const id = "prefix_list_id";
    pub const id_prefix = .pl;
    pub const failed_states: []const []const u8 = &.{ "create-failed", "delete-in-progress", "delete-complete" };

    pub fn own_name(actual: anytype) ?[]const u8 {
        return actual.prefix_list_name;
    }

    pub fn compare(_: anytype, differences: Differences, declared: Declared, actual: anytype) !void {
        try differences.check_text("name", declared.name, actual.prefix_list_name, .in_place);
        // CloudFormation calls this an update, but no request of EC2 changes the family of a list.
        try differences.check_text("address_family", @tagName(declared.address_family), actual.address_family, .replacement);
        try differences.check_number("max_entries", declared.max_entries, actual.max_entries, .in_place);
    }
};

fn compare_entries(reader: anytype, declared: prefix_list.PrefixList, found: *comparison.State.Found) !void {
    const results = reader.comparison;
    const start = results.prefix_list_entries.items.len;
    const texts_start = results.texts.items.len;
    try reader.each_page(declared.region, ec2.GetManagedPrefixListEntries{ .prefix_list_id = found.id.? }, EntryPage{ .comparison = results });
    const entries = results.prefix_list_entries.items[start..];
    if (has_same_entries(declared, entries)) {
        // No result uses these entries, so the next list can use their memory.
        results.prefix_list_entries.shrinkRetainingCapacity(start);
        results.texts.shrinkRetainingCapacity(texts_start);
        return;
    }
    const differences = try results.continue_differences(found.*);
    try differences.add("entries", .{ .prefix_list_entries = entries }, .in_place);
    found.differences = differences.all();
}

/// Copies the entries of a page out of the answer.
const EntryPage = struct {
    comparison: *Comparison,

    pub fn take(page: EntryPage, output: ec2.GetManagedPrefixListEntries.Output) !void {
        const results = page.comparison;
        for (output.entries) |entry| {
            const description = entry.description orelse "";
            results.prefix_list_entries.appendBounded(.{
                .cidr = try results.copy(entry.cidr),
                .description = if (description.len == 0) null else try results.copy(description),
            }) catch return error.TooManyResults;
        }
    }
};

/// Whether AWS has the declared entries and no others, in any order. Neither side has a block twice.
fn has_same_entries(declared: prefix_list.PrefixList, actual: []const PrefixListEntry) bool {
    if (declared.entries.len != actual.len) return false;
    for (declared.entries) |entry| {
        for (actual) |candidate| {
            if (declared.is_same_block(entry.cidr, candidate.cidr)) {
                if (!std.mem.eql(u8, entry.description orelse "", candidate.description orelse "")) return false;
                break;
            }
        } else return false;
    }
    return true;
}
