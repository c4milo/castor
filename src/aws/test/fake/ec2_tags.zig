//! The list of the tags of all resources of the fake EC2.
const std = @import("std");
const ec2_module = @import("ec2.zig");
const limits = @import("limits.zig");

const Call = ec2_module.Call;

/// Lists the tags that have one key and one value. It knows only the filters `key` and `value`, in this order.
pub fn describe_tags(call: Call) Call.Result {
    var key_buffer: Call.Buffer = undefined;
    const key = filter_value(call, &key_buffer, "1", "key") orelse return "InvalidParameterValue";
    var value_buffer: Call.Buffer = undefined;
    const wanted = filter_value(call, &value_buffer, "2", "value") orelse return "InvalidParameterValue";
    var name_buffer: Call.Buffer = undefined;
    if (call.form.get(&name_buffer, "Filter.3.Name", .{}) != null) return "InvalidParameterValue";
    const max_results = call.number("MaxResults") orelse limits.page_max;
    if (max_results < 5 or max_results > limits.page_max) return "InvalidParameterValue";
    var place = call.number("NextToken") orelse 0;
    var written: usize = 0;
    try call.writer.writeAll("<tagSet>");
    while (place < call.ec2.resources_len and written < @min(max_results, call.ec2.page_max)) : (place += 1) {
        const resource = &call.ec2.resources[place];
        const value = resource.tag_value(key) orelse continue;
        if (!std.mem.eql(u8, value, wanted)) continue;
        try call.writer.print("<item><resourceId>{s}</resourceId><resourceType>{s}</resourceType><key>{s}</key><value>{s}</value></item>", .{ resource.id.slice(), @tagName(resource.type), key, value });
        written += 1;
    }
    try call.writer.writeAll("</tagSet>");
    if (place < call.ec2.resources_len) try call.writer.print("<nextToken>{d}</nextToken>", .{place});
    return null;
}

/// The first value of the filter at `position`, or null when the filter there has another name.
fn filter_value(call: Call, buffer: *Call.Buffer, comptime position: []const u8, name: []const u8) ?[]const u8 {
    const found = call.form.get(buffer, "Filter." ++ position ++ ".Name", .{}) orelse return null;
    if (!std.mem.eql(u8, found, name)) return null;
    return call.form.get(buffer, "Filter." ++ position ++ ".Value.1", .{});
}
