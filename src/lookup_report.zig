//! Explains what is wrong with the data sources, at their calls in the files.
const std = @import("std");
const alondra = @import("alondra");
const data_source = @import("resources/aws/data_source.zig");
const data_source_reader = @import("resources/aws/data_source_reader.zig");
const FailureReport = @import("failure_report.zig").FailureReport;
const hidden_strings = @import("hidden_strings.zig");
const limits = @import("limits.zig");
const Mistake = @import("mistake.zig").Mistake;
const uikit = @import("uikit");

const Allocator = std.mem.Allocator;
const Configuration = @import("configuration.zig").Configuration;
const DataSource = data_source.DataSource;
const DataSourceReader = data_source_reader.DataSourceReader;
const Problem = data_source_reader.Problem;

pub const LookupReport = struct {
    /// After the first run of the files.
    configuration: *const Configuration,
    reader: *const DataSourceReader,
    /// The text of each file of the run.
    sources: []const []const u8,

    /// One problem, and where it is in the files.
    pub const Found = struct {
        found: FailureReport.Found,
        reason: std.meta.Tag(Problem.Reason),
        /// The IDs of several matches. Empty for another reason.
        matches: []const []const u8,
        /// The calls that name the data source. The innermost is the first.
        calls: []const alondra.Call,
    };

    /// Writes each problem for a person to read. `columns` is the width of the terminal.
    pub fn write(report: LookupReport, arena: Allocator, canvas: uikit.Canvas, columns: usize) FailureReport.Error!void {
        for (try report.find_problems(arena)) |problem| try problem.found.shown.write(canvas, columns);
        try canvas.end_line();
    }

    pub fn find_problems(report: LookupReport, arena: Allocator) Allocator.Error![]const Found {
        const problems = report.reader.problems.items;
        const hidden = try hidden_strings.hide_in_sources(arena, report.sources);
        const all = try arena.alloc(Found, problems.len);
        for (problems, all) |problem, *one| one.* = try report.explain(arena, hidden, problem);
        return all;
    }

    fn explain(report: LookupReport, arena: Allocator, hidden: []const []const u8, problem: Problem) Allocator.Error!Found {
        const source = &report.configuration.resources.providers.aws.data_sources.items[problem.data_source];
        const ids = try arena.create([limits.shown_matches_max][]const u8);
        const matches = if (problem.reason == .several_matches) report.reader.matches_of(problem.data_source, ids) else &.{};
        // The result points into it.
        const mistake = try arena.create(Mistake);
        mistake.* = .{};
        const text = try report.keep_mistake(arena, mistake, source, problem, matches);
        const failure_report: FailureReport = .{ .failure = &report.configuration.evaluator.failure, .sources = report.sources, .mistake = mistake };
        const calls = try arena.alloc(alondra.Call, source.trace.len());
        for (calls, 0..) |*call, index| call.* = source.trace.call(index);
        return .{
            .found = try failure_report.explain_at(arena, hidden, source.trace.call(0).position, text),
            .reason = problem.reason,
            .matches = matches,
            .calls = calls,
        };
    }

    /// Returns the message, and keeps its parts.
    fn keep_mistake(report: LookupReport, arena: Allocator, mistake: *Mistake, source: *const DataSource, problem: Problem, matches: []const []const u8) Allocator.Error![]const u8 {
        const noun = source.known.noun();
        const selector: []const u8 = @tagName(source.selector);
        const answer = &report.reader.answers.items[problem.data_source];
        switch (problem.reason) {
            .no_match => {
                report.help_with_place(mistake, source);
                if (source.selector == .id) return keep(arena, mistake, source, "id", "no {s} has the ID {s}", .{ noun, source.selector.id });
                return keep(arena, mistake, source, selector, "no {s} has {s}", .{ noun, tags_words(source) });
            },
            .several_matches => |count| {
                mistake.help.print("Add a tag, or give the id of one of them: {s}{s}", .{ try std.mem.join(arena, ", ", matches), if (count > matches.len) " and others" else "" });
                return keep(arena, mistake, source, selector, "{d} {s}s have {s}", .{ count, noun, tags_words(source) });
            },
            .other_value => |other| {
                mistake.help.print("Correct the value, or leave out {s}. castor reads it", .{other.field});
                return keep(arena, mistake, source, other.field, "the {s} {s} has {s}, and not {s}", .{ noun, answer.id, other.actual, other.declared });
            },
            .no_permission => |action| {
                mistake.help.print("Allow the action {s} for the credentials that castor uses", .{action});
                return keep(arena, mistake, source, null, "AWS does not let castor read the {s}", .{noun});
            },
            .declared => |name| {
                mistake.help.print("Use the result of that call, and remove this data source", .{});
                return keep(arena, mistake, source, selector, "the {s} {s} is aws_{t} \"{s}\", which the files declare", .{ noun, answer.id, source.known, name });
            },
            .no_vpc => |vpc_id| {
                report.help_with_place(mistake, source);
                return keep(arena, mistake, source, selector, "AWS does not show the VPC {s} of the {s} {s}", .{ vpc_id, noun, answer.id });
            },
        }
    }

    /// AWS also says that it has no such resource when another account or region has it.
    fn help_with_place(report: LookupReport, mistake: *Mistake, source: *const DataSource) void {
        const resources = &report.configuration.resources;
        const region = resources.get(source.region);
        const shared = if (source.selector == .tags) ". For a resource that another account shares, give id, because AWS does not show its tags" else "";
        mistake.help.print("castor asked for it in {s}, in the account {s}. Another region or account can have it{s}", .{ region.name, resources.get(region.account).id, shared });
    }
};

/// Keeps the parts of a message about a parameter, or about the whole call when `parameter` is null.
fn keep(arena: Allocator, mistake: *Mistake, source: *const DataSource, parameter: ?[]const u8, comptime format: []const u8, arguments: anytype) Allocator.Error![]const u8 {
    const function = source.known.function();
    const reason = try std.fmt.allocPrint(arena, format, arguments);
    // A sentence has a capital letter, and an ID keeps its case.
    mistake.headline.print("{c}{s}", .{ std.ascii.toUpper(reason[0]), reason[1..] });
    const name = parameter orelse {
        mistake.keep_reason(function, 0, "{s}", .{reason});
        return std.fmt.allocPrint(arena, "{s}: {s}", .{ function, reason });
    };
    mistake.add_step(.{ .argument = name });
    mistake.keep_reason(function, name.len, "{s}", .{reason});
    return std.fmt.allocPrint(arena, "{s}: for parameter {s}: {s}", .{ function, name, reason });
}

fn tags_words(source: *const DataSource) []const u8 {
    return if (source.selector.tags.entries.len == 1) "this tag" else "these tags";
}
