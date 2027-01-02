//! Writes what the files declare, what differs from AWS, and what is wrong, for a program to read. docs/json.md lists the
//! lines and their members.
const std = @import("std");
const adoption = @import("resources/adoption.zig");
const alondra = @import("alondra");
const aws = @import("resources/aws/aws.zig");
const data_source = @import("resources/aws/data_source.zig");
const count_unfinished = @import("show_comparison.zig").count_unfinished;
const comparison_module = @import("resources/aws/comparison.zig");
const FailureReport = @import("failure_report.zig").FailureReport;
const disk_image = @import("disk_image.zig");
const iso_image = @import("iso_image.zig");
const json_lines = @import("json_lines.zig");
const mask = @import("builtin/mask.zig");
const LookupReport = @import("lookup_report.zig").LookupReport;
const oci_image = @import("oci_image.zig");
const plan = @import("plan.zig");
const resource = @import("resources/resource.zig");
const resource_list = @import("resources/resource_list.zig");
const show = @import("show.zig");
const show_data_source = @import("show_data_source.zig");
const encrypted_secret = @import("builtin/encrypted_secret.zig");
const uikit = @import("uikit");

const Comparison = comparison_module.Comparison;
const Configuration = @import("configuration.zig").Configuration;
const Difference = comparison_module.Difference;
const Error = json_lines.Error;
const Line = json_lines.Line;
const ResourceList = resource_list.ResourceList;
const Usage = @import("request_limiter.zig").RequestLimiter.Usage;
const Writer = std.Io.Writer;

pub const JsonShow = struct {
    writer: *Writer,
    /// The path of the folder that has the first file. The paths of the lines start with it.
    folder_path: []const u8,

    /// Writes a line for each image and each resource, and then the summary.
    pub fn show_all(json: JsonShow, configuration: *const Configuration) Error!void {
        const resources = &configuration.resources;
        for (configuration.images.entries.items) |*image| {
            var line: Line = try .start(json.writer, "image");
            try json.heading(&line, oci_image.function, image.declaration, &image.trace);
            try write_arguments(&line, resources, image.declaration, .show);
            try line.member("digest", &image.digest.text());
            try line.end();
        }
        for (configuration.isos.entries.items) |*iso| try json.show_image(resources, iso_image.function, iso);
        for (configuration.disks.entries.items) |*disk| try json.show_image(resources, disk_image.function, disk);
        try json.show_data_sources(resources);
        for (resources.entries.items, 0..) |entry, index| {
            var line: Line = try .start(json.writer, "resource");
            switch (entry.resource) {
                inline else => |declared, tag| {
                    try json.heading(&line, @tagName(tag), declared, &entry.trace);
                    try write_provider(&line, declared);
                    try write_place(&line, resources, declared);
                    try write_arguments(&line, resources, declared, .show);
                    const Type = @TypeOf(declared);
                    if (@hasDecl(Type, "computed_field")) try line.member(Type.computed_field, declared.computed_text(resources).slice());
                },
            }
            if (resources.adopted_id(index)) |id| try line.member(adoption.function, id);
            try show_data_source.write_json_unchecked(&line, resources, index);
            try line.end();
        }
        var line: Line = try .start(json.writer, "summary");
        try line.member("resources", resources.entries.items.len);
        try line.member("images", configuration.images_count());
        try line.member("data_sources", show_data_source.count_named(resources));
        try line.member("unchecked", resources.unchecked.items.len);
        try line.end();
    }

    /// Writes the line of an ISO image or a disk image.
    fn show_image(json: JsonShow, resources: *const ResourceList, function: []const u8, image: anytype) Error!void {
        var line: Line = try .start(json.writer, "image");
        try json.heading(&line, function, image.declaration, &image.trace);
        try write_arguments(&line, resources, image.declaration, .show);
        try line.end();
    }

    /// Writes a line for each data source that the files name.
    fn show_data_sources(json: JsonShow, resources: *const ResourceList) Error!void {
        for (resources.providers.aws.data_sources.items) |*source| {
            if (!show_data_source.is_named(source)) continue;
            var line: Line = try .start(json.writer, "data_source");
            try line.member("function", source.known.function());
            try json.write_position(&line, source.trace.call(0).position);
            try show_data_source.write_json(&line, resources, source);
            try line.end();
        }
    }

    /// Writes a line for each resource that is not the same at AWS, and then the summary. `usage` has the requests of the comparison.
    pub fn show_comparison(json: JsonShow, configuration: *const Configuration, comparison: *const Comparison, usage: Usage) Error!void {
        const resources = &configuration.resources;
        const states = comparison.states.items;
        try json.show_data_sources(resources);
        for (resources.entries.items, states, 0..) |*entry, state, index| {
            const outcome = state.outcome();
            if (outcome == .same and !show_data_source.has_unchecked(resources, index)) continue;
            var line: Line = try .start(json.writer, "resource");
            try json.place_heading(&line, resources, index);
            switch (entry.resource) {
                inline else => |declared| {
                    try line.member("status", outcome);
                    if (plan.action_of(state)) |action| try write_action(&line, resources, action, entry.dependencies, states);
                    try write_arguments(&line, resources, declared, .apply);
                    if (state == .found) try write_found(&line, resources, declared, state.found);
                },
            }
            try show_data_source.write_json_unchecked(&line, resources, index);
            try line.end();
        }
        for (comparison.undeclared.items) |undeclared| {
            const region = resources.get(undeclared.region);
            var line: Line = try .start(json.writer, "undeclared");
            try line.member("provider", resource.Provider.aws);
            try line.member("function", undeclared.function);
            try line.member("name", undeclared.name);
            try line.member("account", resources.get(region.account).id);
            try line.member("region", region.name);
            try line.member("id", undeclared.id);
            try line.end();
        }
        try json.write_comparison_summary(resources, comparison, usage);
    }

    fn write_comparison_summary(json: JsonShow, resources: *const ResourceList, comparison: *const Comparison, usage: Usage) Error!void {
        var line: Line = try .start(json.writer, "summary");
        const actions = plan.count_actions(comparison.states.items);
        inline for (std.meta.fields(plan.Action)) |action| try line.member(action.name, actions.get(@enumFromInt(action.value)));
        const counts = comparison.count_outcomes();
        inline for (std.meta.fields(comparison_module.Outcome)) |outcome| try line.member(outcome.name, counts.get(@enumFromInt(outcome.value)));
        const unfinished = count_unfinished(resources, comparison);
        if (unfinished > 0) try line.member("unfinished", unfinished);
        try line.member("undeclared", comparison.undeclared.items.len);
        try line.member("data_sources", show_data_source.count_named(resources));
        try line.member("unchecked", resources.unchecked.items.len);
        try line.member("requests", usage.requests);
        try line.member("seconds_min", usage.seconds());
        if (usage.slowest_operation) |operation| try line.member("slowest_operation", operation);
        try line.end();
    }

    /// Writes a line for each mistake in the files. `arena` keeps the parts of the messages.
    pub fn show_failure(json: JsonShow, report: FailureReport, arena: std.mem.Allocator) FailureReport.Error!void {
        const failure = report.failure;
        for (try report.find_mistakes(arena)) |found| {
            var line = try json.start_mistake(@tagName(failure.kind), found);
            if (report.refused_load) |refused| try line.member("reason", refused.reason);
            // The checks of the types come before the run, so a type error has no calls.
            try json.write_calls(&line, failure.calls());
            try line.end();
        }
        if (failure.type_errors_omitted == 0) return;
        var line: Line = try .start(json.writer, "omitted");
        try line.member("errors", failure.type_errors_omitted);
        try line.end();
    }

    /// Writes a line for each data source that castor cannot use. `arena` keeps the parts of the messages.
    pub fn show_lookup_problems(json: JsonShow, report: LookupReport, arena: std.mem.Allocator) FailureReport.Error!void {
        for (try report.find_problems(arena)) |problem| {
            var line = try json.start_mistake("lookup", problem.found);
            try line.member("reason", problem.reason);
            if (problem.reason == .several_matches) {
                try line.name("matches");
                try line.json.write(problem.matches);
            }
            try json.write_calls(&line, problem.calls);
            try line.end();
        }
    }

    /// Writes why castor cannot do what the person asked, when no line of a file is wrong.
    pub fn show_refusal(json: JsonShow, kind: []const u8, message: []const u8, path: ?[]const u8) Error!void {
        var line: Line = try .start(json.writer, "error");
        try line.member("kind", kind);
        try line.member("message", message);
        if (path) |file| try line.member("file", file);
        try line.end();
    }

    pub fn show_host_refusal(json: JsonShow, kind: []const u8, message: []const u8, service: []const u8, host: ?[]const u8) Error!void {
        var line: Line = try .start(json.writer, "error");
        try line.member("kind", kind);
        try line.member("message", message);
        try line.member("service", service);
        if (host) |name| try line.member("host", name);
        try line.end();
    }

    /// `position` is the one of the `redfish.service`.
    pub fn show_service_refusal(json: JsonShow, kind: []const u8, message: []const u8, service: []const u8, position: alondra.Position) Error!void {
        var line: Line = try .start(json.writer, "error");
        try line.member("kind", kind);
        try line.member("message", message);
        try json.write_position(&line, position);
        try line.member("service", service);
        try line.end();
    }

    fn start_mistake(json: JsonShow, kind: []const u8, found: FailureReport.Found) Error!Line {
        var line: Line = try .start(json.writer, "error");
        try line.member("kind", kind);
        try line.member("message", found.text);
        if (found.shown.place) |place| try json.write_position(&line, .{ .file = place.file, .line = @intCast(place.line), .column = @intCast(place.column) });
        try line.member("headline", found.parts.headline);
        inline for (.{ "function", "parameter", "note", "help" }) |name| {
            if (@field(found.parts, name)) |text| try line.member(name, text);
        }
        return line;
    }

    fn write_calls(json: JsonShow, line: *Line, calls: []const alondra.Call) Error!void {
        if (calls.len == 0) return;
        try line.name("calls");
        try line.json.beginArray();
        for (calls) |call| {
            try line.json.beginObject();
            try line.member("function", call.function);
            try json.write_position(line, call.position);
            try line.json.endObject();
        }
        try line.json.endArray();
    }

    /// Writes the function, the name, and where the files declare the resource.
    pub fn heading(json: JsonShow, line: *Line, function: []const u8, declared: anytype, trace: *const alondra.StackTrace) Error!void {
        try line.member("function", function);
        try line.member("name", show.name_of(declared));
        try json.write_position(line, trace.call(0).position);
    }

    /// Writes which resource a line is about: its function, its name, its place in the files and its place at the provider.
    pub fn place_heading(json: JsonShow, line: *Line, resources: *const ResourceList, index: usize) Error!void {
        const entry = &resources.entries.items[index];
        switch (entry.resource) {
            inline else => |declared, tag| {
                try json.heading(line, @tagName(tag), declared, &entry.trace);
                try write_provider(line, declared);
                try write_place(line, resources, declared);
            },
        }
    }

    /// Writes the resource that failed, for one that castor skipped.
    pub fn write_cause(_: JsonShow, line: *Line, resources: *const ResourceList, index: u32) Error!void {
        try line.name("needs");
        switch (resources.entries.items[index].resource) {
            inline else => |declared| try write_reference(line, resources, alondra.Handle(@TypeOf(declared)){ .index = index }),
        }
    }

    /// Writes where a file has something. The path starts at the current folder, so that a program can open it.
    fn write_position(json: JsonShow, line: *Line, position: alondra.Position) Error!void {
        if (position.file.len == 0) return;
        const folder_path = std.mem.trimEnd(u8, json.folder_path, "/");
        if (std.mem.eql(u8, folder_path, ".")) try line.member("file", position.file) else try line.joined("file", &.{ folder_path, "/", position.file });
        if (position.line == 0) return;
        try line.member("line", position.line);
        try line.member("column", position.column);
    }
};

/// Writes a line with the arguments of a resource alone, for a digest of them. A masked text is not in it, because a person who
/// can read the digest could test guesses of a short text.
pub fn write_arguments_alone(writer: *Writer, resources: *const ResourceList, index: usize) Error!void {
    var line: Line = try .start(writer, "arguments");
    switch (resources.entries.items[index].resource) {
        inline else => |declared| try write_arguments(&line, resources, declared, .show),
    }
    try line.end();
}

fn write_provider(line: *Line, declared: anytype) Error!void {
    try line.member("provider", comptime resource.provider_of(@TypeOf(declared)));
}

/// Writes the ID of the account, and the region of a resource that has one. A resource of CoreWeave has a zone instead, or
/// nothing when it belongs to the whole organization.
fn write_place(line: *Line, resources: *const ResourceList, declared: anytype) Error!void {
    switch (resource.place_of(resources, declared) orelse return) {
        .aws => |location| {
            try line.member("account", resources.get(location.account).id);
            if (location.region) |region| try line.member("region", resources.get(region).name);
        },
        .coreweave => |zone| try line.member("zone", zone),
    }
}

/// Writes the arguments that have a value. The text of `castor apply --dry-run` leaves out the user data, and so does its JSON.
fn write_arguments(line: *Line, resources: *const ResourceList, declared: anytype, comptime command: enum { show, apply }) Error!void {
    try line.name("arguments");
    try line.json.beginObject();
    inline for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
        if (command == .apply and comptime std.mem.eql(u8, field.name, "user_data")) continue;
        if (show.is_shown(field, declared)) {
            try line.name(field.name);
            try write_argument(line, resources, @field(declared, field.name));
        }
    }
    try line.json.endObject();
}

/// Writes the value of an argument.
fn write_argument(line: *Line, resources: *const ResourceList, value: anytype) Error!void {
    const Type = @TypeOf(value);
    if (Type == []const u8) return line.exact(value);
    if (comptime show.function_of_image(Type)) |function| return write_image_reference(line, function, value.name);
    if (Type == mask.MaskableText) return write_maskable(line, value);
    if (Type == iso_image.Kernel) return write_kernel(line, resources, value);
    switch (@typeInfo(Type)) {
        .optional => if (value) |inner| try write_argument(line, resources, inner) else try line.json.write(null),
        .pointer => try write_list(line, resources, value),
        .@"struct" => if (@hasDecl(Type, "is_handle"))
            try write_reference(line, resources, value)
        else if (@hasDecl(Type, "is_dict"))
            try write_dict(line, resources, value)
        else
            try write_record(line, resources, value),
        else => try line.json.write(value),
    }
}

fn write_list(line: *Line, resources: *const ResourceList, items: anytype) Error!void {
    try line.json.beginArray();
    for (items) |item| try write_argument(line, resources, item);
    try line.json.endArray();
}

fn write_kernel(line: *Line, resources: *const ResourceList, kernel: iso_image.Kernel) Error!void {
    switch (kernel) {
        inline else => |value| try write_argument(line, resources, value),
    }
}

fn write_image_reference(line: *Line, function: []const u8, name: []const u8) Error!void {
    try line.json.beginObject();
    try line.member("ref", function);
    try line.member("name", name);
    try line.json.endObject();
}

/// Writes an object for a masked text, because a string could be the text of the file.
fn write_maskable(line: *Line, value: mask.MaskableText) Error!void {
    if (value == .plain) return line.exact(value.plain);
    try line.json.beginObject();
    try line.member("masked", true);
    try line.json.endObject();
}

/// Writes where the secret is.
fn write_secret(line: *Line, resources: *const ResourceList, reference: encrypted_secret.SecretReference) Error!void {
    try line.json.beginObject();
    try line.member("secret", encrypted_secret.function);
    try line.name("file");
    try line.exact(reference.file);
    try line.name("names");
    try write_argument(line, resources, reference.names);
    try line.json.endObject();
}

fn write_dict(line: *Line, resources: *const ResourceList, dict: anytype) Error!void {
    try line.json.beginObject();
    for (dict.entries) |entry| {
        try line.name(entry.key);
        try write_argument(line, resources, entry.value);
    }
    try line.json.endObject();
}

/// Writes the fields that have a value. A boolean is always there, also with its default.
fn write_record(line: *Line, resources: *const ResourceList, record: anytype) Error!void {
    try line.json.beginObject();
    inline for (@typeInfo(@TypeOf(record)).@"struct".fields) |field| {
        if (show.has_value(field, @field(record, field.name))) {
            try line.name(field.name);
            try write_argument(line, resources, @field(record, field.name));
        }
    }
    try line.json.endObject();
}

/// Writes what a handle stands for. The account and the region, or the zone, are always there, because two of them can have
/// a resource with the same name.
fn write_reference(line: *Line, resources: *const ResourceList, handle: anytype) Error!void {
    if (@TypeOf(handle) == alondra.Handle(encrypted_secret.Secret)) return write_secret(line, resources, resources.secrets.get(handle));
    if (data_source.find(resources, handle)) |source| return show_data_source.write_json_reference(line, resources, source);
    const target = resources.target_of(handle);
    const Target = @TypeOf(target);
    try line.json.beginObject();
    try line.member("ref", switch (Target) {
        aws.Account => "aws.account",
        aws.Region => "aws.region",
        else => comptime resource_list.function_of(Target),
    });
    try line.member("name", show.name_of(target));
    switch (Target) {
        aws.Account => try line.member("id", target.id),
        aws.Region => try line.member("account", resources.get(target.account).id),
        else => {
            try write_place(line, resources, target);
            if (comptime resource_list.name_field(Target) == null) try write_key(line, resources, target);
            if (@hasDecl(Target, "reference_list")) try write_reference_list(line, resources, Target.reference_list, @field(target, Target.reference_list));
        },
    }
    try line.json.endObject();
}

/// Writes what identifies a resource without a name, such as the load balancer and the port of a listener.
fn write_key(line: *Line, resources: *const ResourceList, target: anytype) Error!void {
    inline for (@TypeOf(target).key.fields) |field| {
        try line.name(field);
        try write_argument(line, resources, @field(target, field));
    }
}

/// Writes the VPCs of a private hosted zone, because a public zone can have the same name.
fn write_reference_list(line: *Line, resources: *const ResourceList, name: []const u8, items: anytype) Error!void {
    if (items.len == 0) return;
    try line.name(name);
    try write_argument(line, resources, items);
}

/// Writes what castor has to do for a resource, and the resources that it waits for.
fn write_action(line: *Line, resources: *const ResourceList, action: plan.Action, dependencies: []const u32, states: []const comparison_module.State) Error!void {
    try line.member("action", action);
    try line.name("after");
    try line.json.beginArray();
    for (dependencies) |index| {
        if (!plan.must_wait_for(states[index])) continue;
        switch (resources.entries.items[index].resource) {
            inline else => |declared| try write_reference(line, resources, alondra.Handle(@TypeOf(declared)){ .index = index }),
        }
    }
    try line.json.endArray();
}

fn write_found(line: *Line, resources: *const ResourceList, declared: anytype, found: comparison_module.State.Found) Error!void {
    try line.member("id", found.id);
    try line.name("differences");
    try line.json.beginArray();
    for (found.differences) |difference| {
        try line.json.beginObject();
        try line.member("field", difference.field);
        // The text of `castor apply --dry-run` leaves out these values too.
        if (difference.actual != .base64) {
            try write_declared(line, resources, declared, difference.field);
            try line.name("actual");
            try write_actual(line, resources, difference.actual);
        }
        try line.member("change", difference.change);
        try line.json.endObject();
    }
    try line.json.endArray();
}

fn write_declared(line: *Line, resources: *const ResourceList, declared: anytype, name: []const u8) Error!void {
    const Type = @TypeOf(declared);
    if (@hasDecl(Type, "computed_field")) {
        if (std.mem.eql(u8, name, Type.computed_field)) return line.member("declared", declared.computed_text(resources).slice());
    }
    if (std.mem.eql(u8, name, comparison_module.project_field)) return line.member("declared", resources.project.?.name);
    try line.name("declared");
    const parameter = comparison_module.parameter_of(name);
    inline for (@typeInfo(@TypeOf(declared)).@"struct".fields) |field| {
        if (std.mem.eql(u8, field.name, parameter)) return write_argument(line, resources, @field(declared, field.name));
    }
    // Each other difference has the name of a parameter, or of the tag that holds one.
    unreachable;
}

fn write_actual(line: *Line, resources: *const ResourceList, actual: comparison_module.Value) Error!void {
    switch (actual) {
        inline .text, .boolean, .number, .tags, .id, .ids, .prefix_list_entries => |value| try write_argument(line, resources, value),
        .base64 => unreachable,
        .security_group_rules => |rules| {
            try line.json.beginArray();
            for (rules) |rule| {
                try line.json.beginObject();
                inline for (.{ "id", "ip_protocol", "from_port", "to_port" }) |name| try line.member(name, @field(rule, name));
                try line.member(@tagName(rule.peer), rule.peer.text());
                if (rule.description.len > 0) try line.member("description", rule.description);
                try line.json.endObject();
            }
            try line.json.endArray();
        },
        .none => try line.json.write(null),
    }
}
