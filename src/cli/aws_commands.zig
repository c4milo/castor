//! The commands that read from an emulator of AWS for the accounts of a file: `castor apply --dry-run` and
//! `castor identity`. apply_command.zig creates what is missing. `castor adopt` is in adopt_command.zig, and connects in the same way.
const std = @import("std");
const aws_client = @import("io").aws_client;
const castor = @import("castor");
const FileRun = @import("file_run.zig").FileRun;
const Reporter = @import("reporter.zig").Reporter;
const RootFolder = @import("io").RootFolder;
const stdx = @import("stdx");
const stop_signals = @import("stop_signals.zig");

const AwsClient = aws_client.AwsClient;
const Configuration = castor.Configuration;
const Provider = castor.Provider;
const Resources = @FieldType(Configuration, "resources");
const Usage = castor.request_limiter.RequestLimiter.Usage;

/// castor asks this region for the identity of the first credentials when the files name no region.
const default_region = "us-east-1";

/// What a comparison needs.
pub const Inputs = struct {
    init: std.process.Init,
    file_run: *FileRun,
    /// It says where the file is.
    root: RootFolder,
    /// Gets the differences from the emulator.
    comparison: *castor.Comparison,
    /// The files can point into it after the comparison.
    reader: *castor.DataSourceReader,
    crypto: stdx.crypto.Context,
    reporter: Reporter,
};

/// Fills the comparison, and `usage` with the number of requests. Returns false after it has printed why castor could not compare
/// the files with the emulator.
pub fn compare(inputs: Inputs, usage: *Usage) !bool {
    const resources = &inputs.file_run.configuration.resources;
    // Such resources are all of another provider than AWS, so no emulator is necessary.
    if (resources.providers.aws.accounts.items.len == 0 and resources.entries.items.len > 0) {
        inputs.comparison.skip(resources);
        return true;
    }
    var connection: Connection = undefined;
    if (!try connection.open(inputs)) return false;
    defer connection.close();
    if (!try connection.compare()) return false;
    usage.* = connection.client.usage();
    return true;
}

/// A client that has the right identity in each account of the files. It must not move after `open`.
pub const Connection = struct {
    inputs: Inputs,
    client: AwsClient,
    stderr: std.Io.File.Writer,
    buffer: [4096]u8,
    show: castor.IdentityShow,
    /// An account without a region counts as one.
    region_count: usize,

    /// Starts the client, and checks the accounts. Returns false after it has printed why it could not, and then leaves no client.
    pub fn open(connection: *Connection, inputs: Inputs) !bool {
        const resources = &inputs.file_run.configuration.resources;
        connection.inputs = inputs;
        connection.stderr = std.Io.File.stderr().writerStreaming(inputs.init.io, &connection.buffer);
        defer connection.stderr.interface.flush() catch {};
        connection.show = inputs.reporter.show_failures(&connection.stderr.interface);
        connection.region_count = count_regions(resources);
        const show = &connection.show;
        try show.start_provider(.aws);
        const first = try connect(inputs.init, &connection.client, first_region(resources), inputs.crypto, show) orelse return stop(show, 0, connection.region_count);
        var is_ready = false;
        defer if (!is_ready) connection.close();
        connection.client.show_waits(&connection.stderr.interface);
        // A comparison that stops at the last account would waste the time of the first ones.
        const ready = try check_accounts(&connection.client, resources, first.home_region, show);
        is_ready = ready == connection.region_count;
        return if (is_ready) true else stop(show, ready, connection.region_count);
    }

    pub fn close(connection: *Connection) void {
        connection.client.deinit(connection.inputs.init.gpa);
    }

    /// Fills the comparison. Returns false after it has printed why it could not.
    pub fn compare(connection: *Connection) !bool {
        const reporter = connection.inputs.reporter;
        const writer = &connection.stderr.interface;
        defer writer.flush() catch {};
        defer connection.client.show_waits(null);
        // Nothing has changed at AWS yet. Later, castor must write down what it created.
        connection.client.should_stop = stop_signals.came;
        defer connection.client.should_stop = null;
        if (reporter.command == .apply and reporter.json == null) {
            const count = connection.inputs.file_run.configuration.resources.entries.items.len;
            try writer.print("castor: comparing {d} {s} with the emulator\n", .{ count, if (count == 1) "resource" else "resources" });
            writer.flush() catch {};
        }
        return read(connection.inputs, &connection.client, &connection.show, connection.region_count);
    }
};

/// Reads the data sources and the resources of the files.
fn read(inputs: Inputs, client: *AwsClient, show: *castor.IdentityShow, regions: usize) !bool {
    const configuration = inputs.file_run.configuration;
    const resources = &configuration.resources;
    const reporter = inputs.reporter;
    if (resources.providers.aws.data_sources.items.len > 0) {
        inputs.reader.read(resources, client) catch |err| return refuse(client, err, show, regions, reporter);
        if (!try use_answers(inputs.file_run, inputs.reader)) return false;
    }
    // Without a resource, the files need no project.
    if (resources.project != null) inputs.comparison.source_path = .init(inputs.crypto, inputs.root.file_path.?);
    inputs.comparison.run(resources, client) catch |err| {
        return try refuse_resource(configuration, inputs.comparison, inputs.root, reporter) orelse refuse(client, err, show, regions, reporter);
    };
    return true;
}

/// Prints which resource stopped the comparison, and returns false. Returns null when no resource did.
fn refuse_resource(configuration: *const Configuration, comparison: *const castor.Comparison, root: RootFolder, reporter: Reporter) !?bool {
    if (comparison.other_file) |other| return try reporter.refuse_other_file(configuration, other, root);
    if (comparison.same_name) |same_name| return try reporter.refuse_same_name(configuration, same_name);
    if (comparison.refused_adoption) |refused| return try reporter.refuse_adoption(configuration, refused);
    return null;
}

/// Runs the files again with what AWS has for their data sources. Returns whether all of it was right.
fn use_answers(file_run: *FileRun, reader: *castor.DataSourceReader) !bool {
    if (reader.problems.items.len > 0) return file_run.reporter.refuse_data_sources(file_run.configuration, reader, file_run.files);
    return file_run.run_again(reader);
}

/// Prints why castor could not read what AWS has, after all the accounts were right.
fn refuse(client: *const AwsClient, err: anyerror, show: *castor.IdentityShow, regions: usize, reporter: Reporter) !bool {
    switch (err) {
        error.ConnectionFailed => {
            try show_failure(client, show);
            return stop(show, regions, regions);
        },
        error.ServiceError => return reporter.refuse_answer(client.service_error),
        else => return reporter.refuse_command(aws_client.reason(err)),
    }
}

/// Shows why the last call could not connect.
pub fn show_failure(client: *const AwsClient, show: *castor.IdentityShow) !void {
    const failure = client.failure();
    const id = failure.account orelse return show.first_failure(failure);
    try show.start_account(.{ .name = failure.account_name.?, .id = id, .region_columns = 0 });
    try show.account_failure(failure);
}

/// Ends the output after a failure. `ready` of the `regions` were right.
pub fn stop(show: *castor.IdentityShow, ready: usize, regions: usize) !bool {
    try show.end(ready, regions);
    return false;
}

/// Prints the AWS identity (ARN) that castor uses in each account and region of the files. Returns whether it is right in all of them.
pub fn identity(init: std.process.Init, configuration: *const Configuration, crypto: stdx.crypto.Context, reporter: Reporter) !bool {
    const resources = &configuration.resources;
    var show = reporter.show_identities();
    const regions = count_regions(resources);
    var ready: usize = 0;
    if (regions > 0) {
        try show.start_provider(.aws);
        var client: AwsClient = undefined;
        if (try connect(init, &client, first_region(resources), crypto, &show)) |first| {
            defer client.deinit(init.gpa);
            ready = try check_accounts(&client, resources, first.home_region, &show);
        }
    }
    for ([_]Provider{ .coreweave, .redfish }) |provider| {
        if (!has_provider(resources, provider)) continue;
        try show.start_provider(provider);
        try show.not_supported();
    }
    try show.end(ready, regions);
    return ready == regions;
}

/// Starts the client, and shows the identity of the first credentials in the partition of `region`. Returns the identity, which
/// is right until the next call, or null after a failure, which leaves no client.
pub fn connect(init: std.process.Init, client: *AwsClient, region: []const u8, crypto: stdx.crypto.Context, show: *castor.IdentityShow) !?AwsClient.First {
    const options = AwsClient.options_from_environment(init.environ_map, crypto) catch |err| {
        try show.first_failure(AwsClient.failure_of(err));
        return null;
    };
    try client.init(init.gpa, init.io, options);
    errdefer client.deinit(init.gpa);
    const first = client.check_first(region) catch |err| {
        if (err != error.ConnectionFailed) return err;
        try show.first_failure(client.failure());
        client.deinit(init.gpa);
        return null;
    };
    try show.first_credentials(client.source_name(), first.arn);
    return first;
}

fn first_region(resources: *const Resources) []const u8 {
    const regions = resources.providers.aws.regions.items;
    return if (regions.len > 0) regions[0].name else default_region;
}

/// Makes sure that castor has the right identity in each region of each account. Returns in how many regions it has.
fn check_accounts(client: *AwsClient, resources: *const Resources, home_region: []const u8, show: *castor.IdentityShow) !usize {
    var ready: usize = 0;
    for (resources.providers.aws.accounts.items, 0..) |account, index| {
        const regions: RegionNames = .find(resources, index, home_region);
        try show.start_account(.{ .name = account.name, .id = account.id, .region_columns = regions.columns() });
        const failure = try check_account(client, account, regions.slice(), &ready, show) orelse continue;
        // The first credentials are for all the accounts.
        if (failure.account == null) break;
    }
    return ready;
}

/// Checks the regions of one account, and returns the failure that is for all of them, if there is one.
fn check_account(client: *AwsClient, account: castor.AwsAccount, regions: []const []const u8, ready: *usize, show: *castor.IdentityShow) !?castor.ConnectionFailure {
    for (regions) |region| {
        const arn = client.check(account, region) catch |err| {
            if (err != error.ConnectionFailed) return err;
            const failure = client.failure();
            try show.account_failure(failure);
            if (failure.region == null) return failure;
            continue;
        };
        try show.region(region, arn);
        ready.* += 1;
    }
    return null;
}

/// The names of the regions of one account.
const RegionNames = struct {
    memory: [castor.limits.regions_max][]const u8 = undefined,
    len: usize = 0,

    /// An account without a region has only resources such as those of IAM, so castor asks a region that each account has.
    fn find(resources: *const Resources, account_index: usize, home_region: []const u8) RegionNames {
        var names: RegionNames = .{};
        for (resources.providers.aws.regions.items) |region| {
            if (region.account.index == account_index) names.append(region.name);
        }
        if (names.len == 0) names.append(home_region);
        return names;
    }

    fn append(names: *RegionNames, name: []const u8) void {
        names.memory[names.len] = name;
        names.len += 1;
    }

    /// The length of the longest name.
    fn columns(names: *const RegionNames) usize {
        var longest: usize = 0;
        for (names.slice()) |name| longest = @max(longest, name.len);
        return longest;
    }

    fn slice(names: *const RegionNames) []const []const u8 {
        return names.memory[0..names.len];
    }
};

/// The regions of the files. An account without one counts as one.
fn count_regions(resources: *const Resources) usize {
    var count = resources.providers.aws.regions.items.len;
    for (0..resources.providers.aws.accounts.items.len) |index| count += @intFromBool(!has_region(resources, index));
    return count;
}

fn has_region(resources: *const Resources, account_index: usize) bool {
    for (resources.providers.aws.regions.items) |region| if (region.account.index == account_index) return true;
    return false;
}

fn has_provider(resources: *const Resources, provider: Provider) bool {
    for (resources.entries.items) |entry| switch (entry.resource) {
        inline else => |declared| if ((comptime castor.provider_of(@TypeOf(declared))) == provider) return true,
    };
    return false;
}
