//! The part of the program that prints what a command found, as text for a person or as JSON Lines for a program.
const std = @import("std");
const castor = @import("castor");
const io_module = @import("io");

const aws_client = io_module.aws_client;
const Configuration = castor.Configuration;
const Io = std.Io;
const RootFolder = io_module.RootFolder;
const SourceFiles = io_module.source_files.SourceFiles;
const Terminal = Io.Terminal;
const VisibleText = castor.VisibleText;

pub const Reporter = struct {
    io: Io,
    gpa: std.mem.Allocator,
    /// Gets what the command shows. With JSON, it also gets what is wrong, so that a program reads one stream.
    output: Terminal,
    /// The width of the terminal behind `output`, or null for a file or a pipe.
    output_columns: ?usize,
    /// What the standard error can show.
    stderr_mode: Terminal.Mode,
    /// The width of the standard error.
    stderr_columns: usize,
    /// Null for text.
    json: ?castor.JsonShow,
    /// What the messages say that castor cannot do.
    command: enum { compare, apply, run, adopt } = .compare,

    pub fn show(reporter: Reporter, configuration: *const Configuration) !void {
        if (reporter.json) |json| try json.show_all(configuration) else try castor.show(configuration, reporter.output);
    }

    pub fn show_comparison(reporter: Reporter, configuration: *const Configuration, comparison: *const castor.Comparison, usage: castor.request_limiter.RequestLimiter.Usage) !void {
        if (reporter.json) |json| return json.show_comparison(configuration, comparison, usage);
        try castor.show_comparison(configuration, comparison, reporter.output, .{ .columns = reporter.output_columns, .usage = usage });
    }

    /// Prints the mistakes of a file that cannot run.
    pub fn refuse_configuration(reporter: Reporter, configuration: *const Configuration, files: *const SourceFiles) !bool {
        var arena: std.heap.ArenaAllocator = .init(reporter.gpa);
        defer arena.deinit();
        const report: castor.FailureReport = .{
            .failure = &configuration.evaluator.failure,
            .sources = files.sources.items,
            .mistake = configuration.mistake(),
            .refused_load = if (files.refusal) |refused| .{ .path = refused.path, .reason = refused.reason } else null,
        };
        if (reporter.json) |json| {
            try json.show_failure(report, arena.allocator());
            return false;
        }
        var buffer: [4096]u8 = undefined;
        var stderr = Io.File.stderr().writerStreaming(reporter.io, &buffer);
        try report.write(arena.allocator(), .{ .terminal = .{ .writer = &stderr.interface, .mode = reporter.stderr_mode } }, reporter.stderr_columns);
        try stderr.interface.flush();
        return false;
    }

    /// Prints what is wrong with the data sources.
    pub fn refuse_data_sources(reporter: Reporter, configuration: *const Configuration, reader: *const castor.DataSourceReader, files: *const SourceFiles) !bool {
        var arena: std.heap.ArenaAllocator = .init(reporter.gpa);
        defer arena.deinit();
        const report: castor.LookupReport = .{ .configuration = configuration, .reader = reader, .sources = files.sources.items };
        if (reporter.json) |json| {
            try json.show_lookup_problems(report, arena.allocator());
            return false;
        }
        var buffer: [4096]u8 = undefined;
        var stderr = Io.File.stderr().writerStreaming(reporter.io, &buffer);
        try report.write(arena.allocator(), .{ .terminal = .{ .writer = &stderr.interface, .mode = reporter.stderr_mode } }, reporter.stderr_columns);
        try stderr.interface.flush();
        return false;
    }

    /// Reports a file that castor cannot use. The path `-` is the standard input.
    pub fn refuse_file(reporter: Reporter, path: []const u8, reason: []const u8) !bool {
        const name = if (std.mem.eql(u8, path, "-")) "the standard input" else path;
        if (reporter.json) |json| try json.show_refusal("read", reason, path) else std.debug.print("castor: cannot read {f}: {s}\n", .{ VisibleText{ .text = name }, reason });
        return false;
    }

    /// Reports why castor cannot do what `command` says.
    pub fn refuse_command(reporter: Reporter, reason: []const u8) !bool {
        if (reporter.json) |json| try json.show_refusal(reporter.json_kind(), reason, null) else std.debug.print("castor: cannot {t}: {s}\n", .{ reporter.command, reason });
        return false;
    }

    /// The same for a BMC, and for a host of it when castor knows which. The reason names them too.
    pub fn refuse_host(reporter: Reporter, reason: []const u8, service: []const u8, host: ?[]const u8) !bool {
        const json = reporter.json orelse return reporter.refuse_command(reason);
        try json.show_host_refusal(reporter.json_kind(), reason, service, host);
        return false;
    }

    /// The same for a mistake in the arguments of a `redfish.service`. `file` is the path of `position` for a person.
    pub fn refuse_service(reporter: Reporter, reason: []const u8, service: []const u8, position: castor.alondra.Position, file: []const u8) !bool {
        if (reporter.json) |json| {
            try json.show_service_refusal(reporter.json_kind(), reason, service, position);
        } else {
            std.debug.print("castor: cannot {t}: {f}:{d}:{d}: {s}\n", .{ reporter.command, VisibleText{ .text = file }, position.line, position.column, reason });
        }
        return false;
    }

    /// The kind of the error is the name of the command, and `castor apply --dry-run` is what compares.
    fn json_kind(reporter: Reporter) []const u8 {
        return if (reporter.command == .compare) "apply" else @tagName(reporter.command);
    }

    /// Shows the identity at each provider.
    pub fn show_identities(reporter: Reporter) castor.IdentityShow {
        if (reporter.json) |json| return .{ .output = .{ .json = json.writer } };
        return .{ .output = .{ .text = .{ .terminal = reporter.output, .joins_lines = false } }, .line_columns = reporter.output_columns };
    }

    /// Shows why castor could not connect to a provider. The text goes to `stderr`.
    pub fn show_failures(reporter: Reporter, stderr: *Io.Writer) castor.IdentityShow {
        if (reporter.json) |json| return .{ .output = .{ .json = json.writer }, .has_only_failures = true };
        const action = switch (reporter.command) {
            .compare => "compared",
            .adopt => "adopted",
            .apply => "applied",
            // It does not connect to AWS.
            .run => unreachable,
        };
        const canvas: @FieldType(castor.IdentityShow.Output, "text") = .{ .terminal = .{ .writer = stderr, .mode = reporter.stderr_mode }, .joins_lines = false };
        return .{ .output = .{ .text = canvas }, .has_only_failures = true, .line_columns = reporter.stderr_columns, .action = action };
    }

    /// Prints which resource the emulator has twice.
    pub fn refuse_same_name(reporter: Reporter, configuration: *const Configuration, same_name: castor.Comparison.SameName) !bool {
        var reason: Io.Writer.Allocating = .init(reporter.gpa);
        defer reason.deinit();
        try castor.show_same_name(configuration, same_name, &reason.writer);
        return reporter.refuse_command(reason.written());
    }

    /// Prints which resource another file with the same project declares, and how to repair it.
    pub fn refuse_other_file(reporter: Reporter, configuration: *const Configuration, other: castor.Comparison.OtherFile, root: RootFolder) !bool {
        var reason: Io.Writer.Allocating = .init(reporter.gpa);
        defer reason.deinit();
        const writer = &reason.writer;
        try castor.show_other_file(configuration, other, writer);
        try writer.print(". The path of this file is {f}, from {f}, {s}", .{ VisibleText{ .text = root.file_path.? }, VisibleText{ .text = root.path }, root.origin.words() });
        try writer.writeAll(". If the root folder is wrong, give the right one with --root. If this file moved, move it back, because castor cannot follow a file that moved yet. If two files have this project, give each one its own");
        return reporter.refuse_command(reason.written());
    }

    /// Prints which adoption of the files castor cannot do.
    pub fn refuse_adoption(reporter: Reporter, configuration: *const Configuration, refused: castor.Comparison.RefusedAdoption) !bool {
        var reason: Io.Writer.Allocating = .init(reporter.gpa);
        defer reason.deinit();
        try castor.show_refused_adoption(configuration, refused, &reason.writer);
        return reporter.refuse_command(reason.written());
    }

    /// Prints the error that the emulator answered with.
    pub fn refuse_answer(reporter: Reporter, answer: @FieldType(aws_client.AwsClient, "service_error")) !bool {
        var reason: Io.Writer.Allocating = .init(reporter.gpa);
        defer reason.deinit();
        try reason.writer.print("the emulator answered with the status {d}", .{answer.status});
        // A proxy, or moto for a wrong signature, answers without an error in the form of EC2.
        if (answer.code.len > 0) try reason.writer.print(" and {f}: {f}", .{ VisibleText{ .text = answer.code }, VisibleText{ .text = answer.message } });
        return reporter.refuse_command(reason.written());
    }
};
