//! The list of the tags of all resources of the fake EC2.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");

const Call = ec2_module.Call;

/// Lists the tags that have one key. It knows only the filter `key`, with one value.
pub fn describe_tags(call: Call) Call.Result {
    var buffer: Call.Buffer = undefined;
    const filter = call.form.get(&buffer, "Filter.1.Name", .{}) orelse return "MissingParameter";
    if (!std.mem.eql(u8, filter, "key") or call.form.get(&buffer, "Filter.2.Name", .{}) != null) return "InvalidParameterValue";
    const max_results = call.number("MaxResults") orelse limits.page_max;
    if (max_results < 5 or max_results > limits.page_max) return "InvalidParameterValue";
    const key = call.form.get(&buffer, "Filter.1.Value.1", .{}) orelse return "MissingParameter";
    var place = call.number("NextToken") orelse 0;
    var written: usize = 0;
    try call.writer.writeAll("<tagSet>");
    while (place < call.ec2.resources_len and written < @min(max_results, call.ec2.page_max)) : (place += 1) {
        const resource = &call.ec2.resources[place];
        const value = resource.tag_value(key) orelse continue;
        try call.writer.print("<item><resourceId>{s}</resourceId><resourceType>{s}</resourceType><key>{s}</key><value>{s}</value></item>", .{ resource.id.slice(), @tagName(resource.type), key, value });
        written += 1;
    }
    try call.writer.writeAll("</tagSet>");
    if (place < call.ec2.resources_len) try call.writer.print("<nextToken>{d}</nextToken>", .{place});
    return null;
}
