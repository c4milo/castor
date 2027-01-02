//! Compares the arguments that castor requires with the members that AWS's requests require. If an argument that AWS
//! requires had the default null, castor would accept a file that AWS refuses.
//!
//! In the types of the requests, a member without a default is required. That comes from AWS's model, or from
//! `operations.zon`. AWS requires some members only in some cases, and the model does not say so. This file adds them as
//! `unmodeled`.
//!
//! This test does not look for empty lists. The rule `non_empty` of an argument refuses them, and the tests of each
//! resource cover it.
const std = @import("std");
const aws = @import("aws");
const castor = @import("castor");

const auto_scaling = aws.auto_scaling;
const ec2 = aws.ec2;
const elastic_load_balancing_v2 = aws.elastic_load_balancing_v2;
const iam = aws.iam;

/// Where castor gets the value of a required member.
const Source = union(enum) {
    /// From this argument, which the file must give.
    argument: []const u8,
    /// From this argument, which the file must give. The model does not require the member, but AWS does for the resources
    /// that castor declares.
    unmodeled: []const u8,
    /// From this argument, for which castor has a value when the file gives none.
    default: []const u8,
    /// castor chooses the value or builds it, and no single argument gives it.
    castor,
    /// The function `check` of the resource refuses a call that gives none. More than one argument can give the value, or
    /// only some calls need it.
    check,
};

/// For a resource whose request castor has no type for yet. Replace it when castor gets the type.
const no_request = .{};

/// The main requests that make each resource, and the source of each member that they require. The requests for the
/// optional parts of a resource are not here.
const requests = .{
    .vpc = .{.{ ec2.CreateVpc, .{ .cidr_block = unmodeled("cidr_block") } }},
    .vpc_cidr_block = no_request,
    .subnet = .{.{ ec2.CreateSubnet, .{ .vpc_id = argument("vpc"), .cidr_block = unmodeled("cidr_block") } }},
    .internet_gateway = .{.{ ec2.CreateInternetGateway, .{} }},
    .egress_only_internet_gateway = no_request,
    .vpc_gateway_attachment = .{.{ ec2.AttachInternetGateway, .{ .internet_gateway_id = .check, .vpc_id = argument("vpc") } }},
    .nat_gateway = .{.{ ec2.CreateNatGateway, .{ .allocation_id = argument("eip"), .client_token = .castor, .subnet_id = argument("subnet") } }},
    .route_table = .{.{ ec2.CreateRouteTable, .{ .client_token = .castor, .vpc_id = argument("vpc") } }},
    .route = .{.{ ec2.CreateRoute, .{
        .route_table_id = argument("route_table"),
        .destination_cidr_block = .check,
        .target = .check,
    } }},
    .subnet_route_table_association = .{.{ ec2.AssociateRouteTable, .{ .subnet_id = argument("subnet"), .route_table_id = argument("route_table") } }},
    .network_acl = no_request,
    .network_acl_entry = no_request,
    .subnet_network_acl_association = no_request,
    .dhcp_options = no_request,
    .vpc_dhcp_options_association = no_request,
    .flow_log = no_request,
    .vpc_peering_connection = no_request,
    .transit_gateway = no_request,
    .transit_gateway_attachment = no_request,
    .transit_gateway_route_table = no_request,
    .transit_gateway_route_table_association = no_request,
    .transit_gateway_route_table_propagation = no_request,
    .transit_gateway_route = no_request,
    .customer_gateway = no_request,
    .vpn_gateway = no_request,
    .vpn_connection = no_request,
    .vpn_connection_route = no_request,
    // castor has the request of a gateway endpoint only. Other endpoints have no route table, so `check` demands it.
    .vpc_endpoint = .{.{ ec2.CreateVpcEndpoint, .{
        .vpc_id = argument("vpc"),
        .service_name = .check,
        .route_table_ids = .check,
        .client_token = .castor,
    } }},
    .vpc_endpoint_service = no_request,
    .vpc_endpoint_service_permissions = no_request,
    .prefix_list = no_request,
    .security_group = .{.{ ec2.CreateSecurityGroup, .{
        .description = argument("description"),
        .group_name = argument("name"),
        .vpc_id = argument("vpc"),
    } }},
    // The requests of the EBS direct APIs are in `aws.ebs`, and no type of AWS's model says what they require.
    .ebs_snapshot = no_request,
    .image = .{.{ ec2.RegisterImage, .{
        .name = argument("name"),
        .architecture = .castor,
        .boot_mode = .castor,
        .imds_support = .castor,
        .root_device_name = .castor,
        .block_device_mappings = argument("snapshot"),
        .virtualization_type = .castor,
        .ena_support = .castor,
    } }},
    // `check` demands one of image and image_id.
    .instance = .{.{ ec2.RunInstances, .{
        .image_id = .check,
        .instance_type = argument("instance_type"),
        .max_count = .castor,
        .min_count = .castor,
        .security_group_ids = argument("security_groups"),
        .subnet_id = argument("subnet"),
        .metadata_options = .castor,
        .client_token = .castor,
    } }},
    .eip = .{.{ ec2.AllocateAddress, .{} }},
    .network_interface = .{.{ ec2.CreateNetworkInterface, .{
        .client_token = .castor,
        .subnet_id = argument("subnet"),
        .groups = argument("security_groups"),
    } }},
    .network_interface_attachment = .{.{ ec2.AttachNetworkInterface, .{
        .network_interface_id = argument("network_interface"),
        .instance_id = argument("instance"),
        .device_index = argument("device_index"),
    } }},
    .eip_association = .{.{ ec2.AssociateAddress, .{
        .allocation_id = argument("eip"),
        .allow_reassociation = .castor,
        .target = argument("network_interface"),
    } }},
    // `LaunchTemplateData` is the value of `launch_template_data`, with required members of its own.
    .launch_template = .{
        .{ ec2.CreateLaunchTemplate, .{ .client_token = .castor, .launch_template_name = argument("name"), .launch_template_data = .castor } },
        .{ ec2.LaunchTemplateData, .{
            .image_id = .check,
            .instance_type = argument("instance_type"),
            .security_group_ids = argument("security_groups"),
            .metadata_options = .castor,
        } },
    },
    .auto_scaling_group = .{.{ auto_scaling.CreateAutoScalingGroup, .{
        .auto_scaling_group_name = argument("name"),
        .min_size = argument("min_size"),
        .max_size = argument("max_size"),
        .launch_template = unmodeled("launch_template"),
        .vpc_zone_identifier = unmodeled("subnets"),
    } }},
    .load_balancer = .{.{ elastic_load_balancing_v2.CreateLoadBalancer, .{ .name = argument("name"), .subnet_mappings = unmodeled("subnet_mappings") } }},
    .target_group = .{.{ elastic_load_balancing_v2.CreateTargetGroup, .{
        .name = argument("name"),
        .protocol = unmodeled("protocol"),
        .port = unmodeled("port"),
        .vpc_id = unmodeled("vpc"),
    } }},
    .listener = .{.{ elastic_load_balancing_v2.CreateListener, .{
        .load_balancer_arn = argument("load_balancer"),
        .protocol = argument("protocol"),
        .port = argument("port"),
        .default_actions = .check,
    } }},
    .listener_rule = no_request,
    .volume = .{.{ ec2.CreateVolume, .{
        .availability_zone = argument("availability_zone"),
        .encrypted = default("encrypted"),
        .size = argument("size"),
        .volume_type = default("volume_type"),
        .client_token = .castor,
    } }},
    .volume_attachment = .{.{ ec2.AttachVolume, .{
        .device = argument("device"),
        .instance_id = argument("instance"),
        .volume_id = argument("volume"),
    } }},
    .db_subnet_group = no_request,
    .db_parameter_group = no_request,
    .db_instance = no_request,
    .ecr_repository = no_request,
    .ecr_image = no_request,
    .s3_bucket = no_request,
    .s3_bucket_policy = no_request,
    .s3_object = no_request,
    .secrets_manager_secret = no_request,
    .iam_managed_policy = .{.{ iam.CreatePolicy, .{ .policy_name = argument("name"), .policy_document = argument("statements") } }},
    .iam_role = .{.{ iam.CreateRole, .{ .role_name = argument("name"), .assume_role_policy_document = argument("assume_role_policy") } }},
    .iam_instance_profile = .{
        .{ iam.CreateInstanceProfile, .{ .instance_profile_name = argument("name") } },
        .{ iam.AddRoleToInstanceProfile, .{ .instance_profile_name = argument("name"), .role_name = argument("role") } },
    },
    .iam_oidc_provider = no_request,
    .iam_saml_provider = no_request,
    .route53_hosted_zone = no_request,
    .route53_record_set = no_request,
};

fn argument(comptime name: []const u8) Source {
    return .{ .argument = name };
}

fn unmodeled(comptime name: []const u8) Source {
    return .{ .unmodeled = name };
}

fn default(comptime name: []const u8) Source {
    return .{ .default = name };
}

test "castor requires each argument that AWS requires" {
    inline for (@typeInfo(castor.AwsResource).@"union".fields) |resource| {
        if (!@hasField(@TypeOf(requests), resource.name)) @compileError("the test does not name the requests of " ++ resource.name);
        inline for (@field(requests, resource.name)) |request| {
            const mistake = comptime find_mistake(resource.type, request[0], request[1]) orelse continue;
            std.debug.print("{s}, {s}: {s}\n", .{ resource.name, @typeName(request[0]), mistake });
            return error.TestUnexpectedResult;
        }
    }
}

/// `sources` has the `Source` of each member that AWS requires in `Request`. Returns null when all of them are right.
fn find_mistake(comptime Resource: type, comptime Request: type, comptime sources: anytype) ?[]const u8 {
    @setEvalBranchQuota(10_000);
    for (@typeInfo(Request).@"struct".fields) |member| {
        if (member.default_value_ptr == null and !@hasField(@TypeOf(sources), member.name)) return "AWS requires " ++ member.name ++ ", and the test has no source for it";
    }
    for (@typeInfo(@TypeOf(sources)).@"struct".fields) |field| {
        if (!@hasField(Request, field.name)) return "the request has no " ++ field.name;
        const source: Source = @field(sources, field.name);
        const member = @typeInfo(Request).@"struct".fields[std.meta.fieldIndex(Request, field.name).?];
        if ((member.default_value_ptr != null) != (source == .unmodeled)) {
            return "the type of the request " ++ if (source == .unmodeled) "requires " ++ field.name ++ ", so its source is not `unmodeled`" else "does not require " ++ field.name ++ ", so its source must be `unmodeled`";
        }
        if (find_source_mistake(Resource, source)) |mistake| return mistake;
    }
    return null;
}

fn find_source_mistake(comptime Resource: type, comptime source: Source) ?[]const u8 {
    const name = switch (source) {
        .argument, .unmodeled, .default => |name| name,
        .castor, .check => return null,
    };
    if (!@hasField(Resource, name)) return "there is no argument " ++ name;
    const field = @typeInfo(Resource).@"struct".fields[std.meta.fieldIndex(Resource, name).?];
    if (source != .default and field.default_value_ptr != null) return "AWS requires " ++ name ++ ", and castor does not";
    if (@typeInfo(field.type) == .optional) return name ++ " can be None";
    if (source != .default) return null;
    const value = field.defaultValue() orelse return name ++ " has no default";
    return if (@typeInfo(field.type) == .pointer and value.len == 0) "the default of " ++ name ++ " is empty" else null;
}

test "each kind of mistake" {
    const Request = struct { vpc_id: []const u8, name: ?[]const u8 = null };
    const Resource = struct { vpc: u8, other_vpc: ?u8, zone: u8 = 1, other_zone: ?u8 = 1, subnets: []const u8 = &.{} };
    const cases = comptime .{
        .{ .{ .vpc_id = argument("vpc") }, null },
        .{ .{ .vpc_id = default("zone") }, null },
        .{ .{ .vpc_id = .castor }, null },
        .{ .{}, "AWS requires vpc_id, and the test has no source for it" },
        .{ .{ .vpc_id = argument("vpc"), .name = unmodeled("vpc") }, null },
        .{ .{ .vpc_id = argument("vpc"), .name = unmodeled("zone") }, "AWS requires zone, and castor does not" },
        .{ .{ .vpc_id = argument("vpc"), .name = argument("vpc") }, "the type of the request does not require name, so its source must be `unmodeled`" },
        .{ .{ .vpc_id = unmodeled("vpc") }, "the type of the request requires vpc_id, so its source is not `unmodeled`" },
        .{ .{ .vpc_id = argument("vpc"), .id = argument("vpc") }, "the request has no id" },
        .{ .{ .vpc_id = argument("subnet") }, "there is no argument subnet" },
        .{ .{ .vpc_id = argument("zone") }, "AWS requires zone, and castor does not" },
        .{ .{ .vpc_id = argument("other_vpc") }, "other_vpc can be None" },
        .{ .{ .vpc_id = default("vpc") }, "vpc has no default" },
        .{ .{ .vpc_id = default("other_zone") }, "other_zone can be None" },
        .{ .{ .vpc_id = default("subnets") }, "the default of subnets is empty" },
    };
    inline for (cases) |case| try std.testing.expectEqualDeep(@as(?[]const u8, case[1]), comptime find_mistake(Resource, Request, case[0]));
}

test {
    // `-Dtest-filter` can leave out every test that uses castor, and castor names what stdx needs to link.
    _ = castor;
}
