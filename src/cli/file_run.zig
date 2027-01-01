//! The part of the program that runs the first file, once or twice.
const std = @import("std");
const castor = @import("castor");
const ArgumentsFile = @import("arguments_file.zig").ArgumentsFile;
const Reporter = @import("reporter.zig").Reporter;
const SourceFiles = @import("io").source_files.SourceFiles;

/// The runs of one command. It must not move after the configuration has its printer.
pub const FileRun = struct {
    file_name: []const u8,
    /// The text of the first file.
    source: []const u8,
    configuration: *castor.Configuration,
    files: *SourceFiles,
    reporter: Reporter,
    /// The path of the values for `main`, or null when the command has none.
    arguments_path: ?[]const u8,
    arguments: ArgumentsFile,
    /// The second run prints the same as the first, so castor drops it.
    is_silent: bool = false,

    /// Runs the file, and calls `main` when the command has arguments for it. Returns whether all of it was right.
    pub fn run(one: *FileRun) !bool {
        const configuration = one.configuration;
        const path = one.arguments_path orelse {
            configuration.run(one.file_name, one.source) catch return one.reporter.refuse_configuration(configuration, one.files);
            return true;
        };
        const arguments = one.arguments.read(one.reporter.io, path) catch |err| switch (err) {
            error.Refused => return one.reporter.refuse_file(path, one.arguments.reason),
            error.OutOfMemory => return err,
        };
        configuration.call(one.file_name, one.source, "main", arguments) catch return one.reporter.refuse_configuration(configuration, one.files);
        return true;
    }

    /// Runs the file again, with what AWS has for its data sources.
    pub fn run_again(one: *FileRun, reader: *const castor.DataSourceReader) !bool {
        one.configuration.reset_with_answers(reader.answers.items);
        one.is_silent = true;
        return one.run();
    }

    /// The printer of the configuration. What a file prints goes to the standard error, so that the standard output has only
    /// what the command writes.
    pub fn print(context: ?*anyopaque, line: []const u8) void {
        const one: *const FileRun = @ptrCast(@alignCast(context.?));
        if (!one.is_silent) std.debug.print("{f}\n", .{castor.VisibleText{ .text = line, .context = .printed }});
    }
};
