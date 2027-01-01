//! The XML of the fake EC2, in the form of the examples in its API reference.
const std = @import("std");
const resource_module = @import("resource.zig");

const Resource = resource_module.Resource;
const Writer = std.Io.Writer;

const request_id = "59dbff89-35bd-4eac-99ed-be587EXAMPLE";
const declaration = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n";

pub fn open(writer: *Writer, action: []const u8) Writer.Error!void {
    try writer.print(declaration ++ "<{s}Response xmlns=\"http://ec2.amazonaws.com/doc/2016-11-15/\"><requestId>" ++ request_id ++ "</requestId>", .{action});
}

pub fn close(writer: *Writer, action: []const u8) Writer.Error!void {
    try writer.print("</{s}Response>", .{action});
}

pub fn write_error(writer: *Writer, code: []const u8) Writer.Error!void {
    try writer.print(declaration ++ "<Response><Errors><Error><Code>{s}</Code><Message>The fake EC2 refuses this request.</Message></Error></Errors><RequestID>" ++ request_id ++ "</RequestID></Response>", .{code});
}

/// Writes a VPC, a subnet or an internet gateway without its tags. `vpc` is the one of a subnet, or the one that an internet
/// gateway is attached to.
pub fn write_network(writer: *Writer, resource: *const Resource, vpc: ?*const Resource) Writer.Error!void {
    const id = resource.id.slice();
    switch (resource.type) {
        .vpc => {
            try writer.print("<vpcId>{s}</vpcId><ownerId>{s}</ownerId><state>{s}</state><cidrBlock>{s}</cidrBlock>", .{ id, resource.owner_id, resource.state.?, resource.cidr_block.slice() });
            try writer.print("<cidrBlockAssociationSet><item><cidrBlock>{s}</cidrBlock><associationId>vpc-cidr-assoc-1</associationId><cidrBlockState><state>associated</state></cidrBlockState></item>{s}</cidrBlockAssociationSet>", .{ resource.cidr_block.slice(), resource.ipv4_associations.slice() });
            try writer.print("<ipv6CidrBlockAssociationSet>{s}</ipv6CidrBlockAssociationSet>", .{resource.ipv6_associations.slice()});
            try writer.print("<dhcpOptionsId>{s}</dhcpOptionsId>", .{resource.dhcp_options_id});
            try writer.print("<instanceTenancy>default</instanceTenancy><isDefault>{}</isDefault>{s}", .{ resource.is_default, resource.xml.slice() });
        },
        .subnet => {
            try writer.print("<subnetId>{s}</subnetId><ownerId>{s}</ownerId><state>{s}</state><vpcId>{s}</vpcId><cidrBlock>{s}</cidrBlock>", .{ id, resource.owner_id, resource.state.?, vpc.?.id.slice(), resource.cidr_block.slice() });
            try writer.print("<ipv6CidrBlockAssociationSet>{s}</ipv6CidrBlockAssociationSet><assignIpv6AddressOnCreation>{}</assignIpv6AddressOnCreation><availabilityZone>{s}</availabilityZone><availableIpAddressCount>251</availableIpAddressCount>", .{ resource.ipv6_associations.slice(), resource.assign_ipv6_address_on_creation, resource.availability_zone.slice() });
            try writer.print("<defaultForAz>{}</defaultForAz><mapPublicIpOnLaunch>{}</mapPublicIpOnLaunch>{s}", .{ resource.is_default, resource.map_public_ip_on_launch, resource.xml.slice() });
        },
        .@"internet-gateway" => {
            try writer.print("<internetGatewayId>{s}</internetGatewayId><ownerId>111122223333</ownerId>", .{id});
            if (vpc) |attached| {
                try writer.print("<attachmentSet><item><vpcId>{s}</vpcId>", .{attached.id.slice()});
                if (resource.state) |state| try writer.print("<state>{s}</state>", .{state});
                try writer.writeAll("</item></attachmentSet>");
            } else try writer.writeAll("<attachmentSet/>");
        },
        else => unreachable,
    }
}

pub fn write_tags(writer: *Writer, resource: *const Resource) Writer.Error!void {
    if (resource.tags_len == 0) return writer.writeAll("<tagSet/>");
    try writer.writeAll("<tagSet>");
    for (resource.tags[0..resource.tags_len]) |*tag| {
        try writer.writeAll("<item><key>");
        try write_text(writer, tag.key.slice());
        try writer.writeAll("</key><value>");
        try write_text(writer, tag.value.slice());
        try writer.writeAll("</value></item>");
    }
    try writer.writeAll("</tagSet>");
}

pub fn write_text(writer: *Writer, text: []const u8) Writer.Error!void {
    for (text) |byte| switch (byte) {
        '&' => try writer.writeAll("&amp;"),
        '<' => try writer.writeAll("&lt;"),
        '>' => try writer.writeAll("&gt;"),
        else => try writer.writeByte(byte),
    };
}
