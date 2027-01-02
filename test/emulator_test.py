# /// script
# requires-python = ">=3.10"
# dependencies = ["moto[server,ec2,elbv2,iam,sts]==5.2.7"]
# ///
"""Runs `castor apply --dry-run`, `castor adopt` and `castor identity` with moto, an emulator of AWS that checks the signature
of each request.

Usage: uv run test/emulator_test.py zig-out/bin/castor

`zig build test` does not run it, because it needs Python and moto. It sends nothing to AWS.
"""

import hashlib
import ipaddress
import json
import logging
import os
import pathlib
import subprocess
import sys
import tempfile
import urllib.request

import boto3
from botocore.config import Config
from moto.server import ThreadedMotoServer

ACCOUNT = "123456789012"
OTHER_ACCOUNT = "444444444444"
REGION = "us-east-1"
FILE = """
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "us-east-1")
web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16", tags = {"team": "web"})
subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
gateway = aws.internet_gateway(name = "web", region = region)
attachment = aws.vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
group = aws.security_group(
    name = "web",
    vpc = web,
    description = "web",
    ingress = [Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")],
    egress = [Egress(cidr_ip = "0.0.0.0/0")],
)
aws.eip(name = "web", region = region)
server = aws.instance(
    name = "server",
    subnet = subnet,
    image_id = "ami-0123456789abcdef0",
    instance_type = "m7a.large",
    security_groups = [group],
)
router = aws.network_interface(
    name = "router",
    subnet = subnet,
    security_groups = [group],
    description = "Router",
    private_ip_address = "10.0.0.10",
    source_dest_check = False,
)
# moto ignores a request that changes `DeleteOnTermination`, so this file has the value that moto gives.
aws.network_interface_attachment(network_interface = router, instance = server, device_index = 1, delete_on_termination = False)
public = aws.eip(name = "router", region = region)
aws.eip_association(eip = public, network_interface = router)
aws.volume(name = "data", region = region, availability_zone = "us-east-1a", size = 10)
"""

# What connects VPCs. It is in another region, where the resources of FILE do not count.
CONNECTIONS = """
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "eu-west-1")
app = aws.vpc(name = "app", region = region, cidr_block = "10.0.0.0/16")
data = aws.vpc(name = "data", region = region, cidr_block = "10.1.0.0/16")
subnet = aws.subnet(name = "app-a", vpc = app, cidr_block = "10.0.0.0/24", availability_zone = "eu-west-1a")
peering = aws.vpc_peering_connection(name = "app-data", vpc = app, peer_vpc = data)
hub = aws.transit_gateway(name = "hub", region = region, description = "The hub")
aws.transit_gateway_attachment(name = "app", transit_gateway = hub, vpc = app, subnets = [subnet])
offices = aws.prefix_list(
    name = "offices",
    region = region,
    address_family = "IPv4",
    max_entries = 5,
    entries = [PrefixListEntry(cidr = "192.0.2.0/24", description = "Lisbon"), PrefixListEntry(cidr = "198.51.100.0/24")],
)
group = aws.security_group(
    name = "app",
    vpc = app,
    description = "app",
    ingress = [
        Ingress(ip_protocol = "icmp", from_port = 8, to_port = -1, cidr_ip = "10.0.0.0/8"),
        Ingress(from_port = 443, to_port = 443, cidr_ipv6 = "2001:db8::/32"),
        Ingress(from_port = 22, to_port = 22, source_prefix_list = offices),
    ],
    egress = [Egress(cidr_ip = "0.0.0.0/0")],
)
balancer = aws.load_balancer(name = "app", type = "network", scheme = "internal", subnet_mappings = [SubnetMapping(subnet = subnet)], security_groups = [group])
service = aws.vpc_endpoint_service(name = "app", network_load_balancers = [balancer])
aws.vpc_endpoint_service_permissions(service = service, allowed_principals = ["arn:aws:iam::111122223333:root"])
aws.vpc_endpoint(name = "ec2", vpc = app, vpc_endpoint_type = "Interface", service_name = "com.amazonaws.eu-west-1.ec2", subnets = [subnet], security_groups = [group])
routes = aws.route_table(name = "app", vpc = app)
aws.vpc_endpoint(name = "s3", vpc = app, service_name = "com.amazonaws.eu-west-1.s3", route_tables = [routes])
aws.route(route_table = routes, destination_cidr_block = "10.1.0.0/16", vpc_peering_connection = peering)
aws.route(route_table = routes, destination_cidr_block = "10.2.0.0/16", transit_gateway = hub)
"""

# The IPv6 blocks of a VPC, and what uses them. It is in a third region.
IPV6 = """
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "us-west-2")
web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
aws.vpc_cidr_block(vpc = web, cidr_block = "10.8.0.0/16")
aws.vpc_cidr_block(vpc = web, amazon_provided_ipv6_cidr_block = True)
subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.8.0.0/24", availability_zone = "us-west-2a", ipv6_cidr_block_index = 10)
outbound = aws.egress_only_internet_gateway(name = "web", vpc = web)
routes = aws.route_table(name = "web", vpc = web)
aws.route(route_table = routes, destination_ipv6_cidr_block = "::/0", egress_only_internet_gateway = outbound)
"""

# What controls and records the traffic of a VPC. It is in a fourth region.
CONTROLS = """
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "ap-southeast-2")
web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "ap-southeast-2a")
options = aws.dhcp_options(name = "web", region = region, domain_name = "example.com", domain_name_servers = ["10.0.0.2", "10.0.0.3"])
aws.vpc_dhcp_options_association(vpc = web, dhcp_options = options)
acl = aws.network_acl(name = "web", vpc = web)
aws.network_acl_entry(network_acl = acl, rule_number = 100, protocol = "tcp", rule_action = "allow", cidr_block = "10.0.0.0/8", from_port = 443, to_port = 443)
aws.network_acl_entry(network_acl = acl, egress = True, rule_number = 100, protocol = "-1", rule_action = "allow", cidr_block = "0.0.0.0/0")
aws.subnet_network_acl_association(subnet = subnet, network_acl = acl)
writer = aws.iam_role(name = "writer", account = production, assume_role_policy = [Statement(actions = ["sts:AssumeRole"], principal_service = "vpc-flow-logs.amazonaws.com")])
aws.flow_log(name = "web", vpc = web, traffic_type = "ALL", log_group_name = "web", deliver_logs_permission = writer)
"""

# A VPN to each type of gateway of AWS, and the route tables of the transit gateway. It is in a fifth region.
VPN = """
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "us-east-2")
web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-2a")
office = aws.customer_gateway(name = "office", region = region, ip_address = "192.0.2.1", bgp_asn = 65010)
side = aws.vpn_gateway(name = "web", region = region)
aws.vpc_gateway_attachment(vpc = web, vpn_gateway = side)
aws.vpn_connection(name = "side", customer_gateway = office, vpn_gateway = side)
hub = aws.transit_gateway(name = "hub", region = region, default_route_table_association = "disable", default_route_table_propagation = "disable")
attachment = aws.transit_gateway_attachment(name = "web", transit_gateway = hub, vpc = web, subnets = [subnet])
link = aws.vpn_connection(name = "hub", customer_gateway = office, transit_gateway = hub)
table = aws.transit_gateway_route_table(name = "main", transit_gateway = hub)
aws.transit_gateway_route_table_association(transit_gateway_route_table = table, transit_gateway_attachment = attachment)
aws.transit_gateway_route_table_propagation(transit_gateway_route_table = table, transit_gateway_attachment = attachment)
aws.transit_gateway_route(transit_gateway_route_table = table, destination_cidr_block = "10.8.0.0/16", transit_gateway_attachment = attachment)
aws.transit_gateway_route(transit_gateway_route_table = table, destination_cidr_block = "10.9.0.0/16", blackhole = True)
"""

# An AMI of a disk image, and an instance of it. It is in a sixth region.
IMAGES = """
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "eu-central-1")
web = aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
subnet = aws.subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "eu-central-1a")
group = aws.security_group(name = "web", vpc = web, description = "web", ingress = [], egress = [Egress(cidr_ip = "0.0.0.0/0")])
files = oci_image(name = "web", files = {"/server": "server"}, architecture = "amd64", entrypoint = ["/server"])
snapshot = aws.ebs_snapshot(name = "web", region = region, disk_image = disk_image(name = "web", image = files, kernel = "kernel"))
image = aws.image(name = "web", snapshot = snapshot)
aws.instance(name = "web", subnet = subnet, image = image, instance_type = "m7a.large", security_groups = [group])
"""


# castor only reads the VPC, the subnet and the first group. It declares the others in them.
DATA_SOURCES_FILE = """
account = aws.account(name = "production", id = "123456789012")
stockholm = aws.region(account = account, name = "eu-north-1")
shared = aws.data.vpc(region = stockholm, tags = {"Name": "shared"}, cidr_block = "%s")
private = aws.data.subnet(region = stockholm, id = "%s", vpc = shared)
office = aws.data.security_group(region = stockholm, id = "%s")
aws.subnet(name = "web-a", vpc = shared, cidr_block = "%s", availability_zone = "eu-north-1a")
aws.security_group(
    name = "web",
    vpc = shared,
    description = "The web servers",
    ingress = [Ingress(from_port = 443, to_port = 443, source_security_group = office)],
    egress = [],
)
"""


# Two accounts, and a role in each one.
ACCOUNTS = """
production = aws.account(name = "production", id = "123456789012", role_name = "deploy/production")
staging = aws.account(name = "staging", id = "444444444444", role_name = "staging")
aws.vpc(name = "web", region = aws.region(account = production, name = "ca-central-1"), cidr_block = "10.0.0.0/16", enable_dns_hostnames = False)
aws.vpc(name = "web", region = aws.region(account = staging, name = "ca-central-1"), cidr_block = "10.0.0.0/16", enable_dns_hostnames = False)
"""
# The policy of the role `castor` does not let it assume this role.
REFUSED_ROLE = """
aws.region(account = aws.account(name = "test", id = "555555555555", role_name = "refused"), name = "ca-central-1")
"""


class Emulator:
    def __init__(self):
        logging.getLogger("werkzeug").setLevel(logging.ERROR)
        self.server = ThreadedMotoServer("127.0.0.1", 0, verbose=False)
        self.server.start()
        self.url = "http://{}:{}".format(*self.server.get_host_and_port())

    def client(self, service, credentials=None, region=REGION, account=None):
        """Makes a client. With `account`, moto takes its requests for this account, and not for that of the credentials."""
        keys = credentials or {"AccessKeyId": "AKIAEXAMPLE", "SecretAccessKey": "example", "SessionToken": None}
        client = boto3.client(
            service,
            endpoint_url=self.url,
            region_name=region,
            aws_access_key_id=keys["AccessKeyId"],
            aws_secret_access_key=keys["SecretAccessKey"],
            aws_session_token=keys["SessionToken"],
            config=Config(retries={"max_attempts": 1}),
        )
        if account:
            client.meta.events.register("before-call", lambda params, **_: params["headers"].update({"x-moto-account-id": account}))
        return client

    def make_account_roles(self):
        """Makes the roles of ACCOUNTS, and a VPC in the second account only. Returns the ID of the VPC."""
        trust = {"Effect": "Allow", "Principal": {"AWS": "*"}, "Action": "sts:AssumeRole"}
        allowed = {"Effect": "Allow", "Action": ["ec2:*"], "Resource": "*"}
        for account, name, path in ((ACCOUNT, "production", "/deploy/"), (OTHER_ACCOUNT, "staging", "/")):
            iam = self.client("iam", account=account)
            iam.create_role(RoleName=name, Path=path, AssumeRolePolicyDocument=policy(trust))
            iam.put_role_policy(RoleName=name, PolicyName="ec2", PolicyDocument=policy(allowed))
        ec2 = self.client("ec2", region="ca-central-1", account=OTHER_ACCOUNT)
        return ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=tags("vpc", "web"))["Vpc"]["VpcId"]

    def assume_role(self):
        """Makes a role that can use EC2, and returns temporary credentials for it."""
        iam = self.client("iam")
        trust = {"Effect": "Allow", "Principal": {"AWS": "*"}, "Action": "sts:AssumeRole"}
        allowed = {"Effect": "Allow", "Action": ["ec2:*", "elasticloadbalancing:*"], "Resource": "*"}
        roles = [f"arn:aws:iam::{ACCOUNT}:role/deploy/production", f"arn:aws:iam::{OTHER_ACCOUNT}:role/staging"]
        iam.create_role(RoleName="castor", AssumeRolePolicyDocument=policy(trust))
        iam.put_role_policy(RoleName="castor", PolicyName="ec2", PolicyDocument=policy(allowed))
        assume = {"Effect": "Allow", "Action": "sts:AssumeRole", "Resource": roles}
        iam.put_role_policy(RoleName="castor", PolicyName="roles", PolicyDocument=policy(assume))
        arn = f"arn:aws:iam::{ACCOUNT}:role/castor"
        return self.client("sts").assume_role(RoleArn=arn, RoleSessionName="castor")["Credentials"]

    def check_signatures(self):
        """From now on, moto refuses a request with a wrong signature."""
        url = self.url + "/moto-api/reset-auth"
        urllib.request.urlopen(urllib.request.Request(url, data=b"0", headers={"Content-Type": "text/plain"}))


def policy(statement):
    return json.dumps({"Version": "2012-10-17", "Statement": [statement]})


def tags(kind, name, **others):
    pairs = {"castor:project": "shop", "castor:name": name, **others}
    return [{"ResourceType": kind, "Tags": [{"Key": key, "Value": value} for key, value in pairs.items()]}]


def make_resources(ec2):
    """Makes what FILE declares."""
    ids = {}
    ids["vpc"] = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=tags("vpc", "web", team="web"))["Vpc"]["VpcId"]
    ec2.modify_vpc_attribute(VpcId=ids["vpc"], EnableDnsHostnames={"Value": False})
    ids["subnet"] = ec2.create_subnet(
        VpcId=ids["vpc"], CidrBlock="10.0.0.0/24", AvailabilityZone="us-east-1a", TagSpecifications=tags("subnet", "web-a")
    )["Subnet"]["SubnetId"]
    gateway = ec2.create_internet_gateway(TagSpecifications=tags("internet-gateway", "web"))
    ids["gateway"] = gateway["InternetGateway"]["InternetGatewayId"]
    ec2.attach_internet_gateway(VpcId=ids["vpc"], InternetGatewayId=ids["gateway"])
    ids["group"] = ec2.create_security_group(
        GroupName="web", Description="web", VpcId=ids["vpc"], TagSpecifications=tags("security-group", "web")
    )["GroupId"]
    https = {"IpProtocol": "tcp", "FromPort": 443, "ToPort": 443, "IpRanges": [{"CidrIp": "0.0.0.0/0"}]}
    ec2.authorize_security_group_ingress(GroupId=ids["group"], IpPermissions=[https])
    ec2.allocate_address(TagSpecifications=tags("elastic-ip", "web"))
    ids["volume"] = ec2.create_volume(
        AvailabilityZone="us-east-1a", Size=10, VolumeType="gp3", Iops=3000, Throughput=125, Encrypted=True,
        TagSpecifications=tags("volume", "data"),
    )["VolumeId"]
    make_router(ec2, ids)
    return ids


def make_router(ec2, ids):
    """Makes an instance, and a second network interface for it with an elastic IP."""
    ids["instance"] = ec2.run_instances(
        ImageId="ami-0123456789abcdef0", InstanceType="m7a.large", MinCount=1, MaxCount=1, SubnetId=ids["subnet"],
        SecurityGroupIds=[ids["group"]], TagSpecifications=tags("instance", "server"),
    )["Instances"][0]["InstanceId"]
    ids["interface"] = ec2.create_network_interface(
        SubnetId=ids["subnet"], Groups=[ids["group"]], Description="Router", PrivateIpAddress="10.0.0.10",
        TagSpecifications=tags("network-interface", "router"),
    )["NetworkInterface"]["NetworkInterfaceId"]
    ec2.modify_network_interface_attribute(NetworkInterfaceId=ids["interface"], SourceDestCheck={"Value": False})
    ec2.attach_network_interface(NetworkInterfaceId=ids["interface"], InstanceId=ids["instance"], DeviceIndex=1)
    ids["public"] = ec2.allocate_address(TagSpecifications=tags("elastic-ip", "router"))["AllocationId"]
    ec2.associate_address(AllocationId=ids["public"], NetworkInterfaceId=ids["interface"])


def make_connections(ec2, elb):
    """Makes what CONNECTIONS declares."""
    ids = {}
    for name, block in (("app", "10.0.0.0/16"), ("data", "10.1.0.0/16")):
        ids[name] = ec2.create_vpc(CidrBlock=block, TagSpecifications=tags("vpc", name))["Vpc"]["VpcId"]
        ec2.modify_vpc_attribute(VpcId=ids[name], EnableDnsHostnames={"Value": False})
    ids["subnet"] = ec2.create_subnet(
        VpcId=ids["app"], CidrBlock="10.0.0.0/24", AvailabilityZone="eu-west-1a", TagSpecifications=tags("subnet", "app-a")
    )["Subnet"]["SubnetId"]
    ids["peering"] = ec2.create_vpc_peering_connection(
        VpcId=ids["app"], PeerVpcId=ids["data"], TagSpecifications=tags("vpc-peering-connection", "app-data")
    )["VpcPeeringConnection"]["VpcPeeringConnectionId"]
    ec2.accept_vpc_peering_connection(VpcPeeringConnectionId=ids["peering"])
    ids["hub"] = ec2.create_transit_gateway(
        Description="The hub", Options={"AmazonSideAsn": 64512}, TagSpecifications=tags("transit-gateway", "hub")
    )["TransitGateway"]["TransitGatewayId"]
    attachment = ec2.create_transit_gateway_vpc_attachment(TransitGatewayId=ids["hub"], VpcId=ids["app"], SubnetIds=[ids["subnet"]])
    # moto ignores the tags in the request that makes an attachment.
    attachment_id = attachment["TransitGatewayVpcAttachment"]["TransitGatewayAttachmentId"]
    ec2.create_tags(Resources=[attachment_id], Tags=tags("", "app")[0]["Tags"])
    ids["offices"] = ec2.create_managed_prefix_list(
        PrefixListName="offices", MaxEntries=5, AddressFamily="IPv4",
        Entries=[{"Cidr": "192.0.2.0/24", "Description": "Lisbon"}, {"Cidr": "198.51.100.0/24"}],
        TagSpecifications=tags("prefix-list", "offices"),
    )["PrefixList"]["PrefixListId"]
    ids["group"] = ec2.create_security_group(
        GroupName="app", Description="app", VpcId=ids["app"], TagSpecifications=tags("security-group", "app")
    )["GroupId"]
    ec2.authorize_security_group_ingress(GroupId=ids["group"], IpPermissions=[
        {"IpProtocol": "icmp", "FromPort": 8, "ToPort": -1, "IpRanges": [{"CidrIp": "10.0.0.0/8"}]},
        {"IpProtocol": "tcp", "FromPort": 443, "ToPort": 443, "Ipv6Ranges": [{"CidrIpv6": "2001:db8::/32"}]},
        {"IpProtocol": "tcp", "FromPort": 22, "ToPort": 22, "PrefixListIds": [{"PrefixListId": ids["offices"]}]},
    ])
    make_endpoints(ec2, elb, ids)
    return ids


def make_endpoints(ec2, elb, ids):
    """Makes an endpoint service and two endpoints, and the routes."""
    balancer = elb.create_load_balancer(Name="app", Type="network", Scheme="internal", Subnets=[ids["subnet"]])
    ids["service"] = ec2.create_vpc_endpoint_service_configuration(
        NetworkLoadBalancerArns=[balancer["LoadBalancers"][0]["LoadBalancerArn"]], AcceptanceRequired=True,
        TagSpecifications=tags("vpc-endpoint-service", "app"),
    )["ServiceConfiguration"]["ServiceId"]
    ec2.modify_vpc_endpoint_service_permissions(ServiceId=ids["service"], AddAllowedPrincipals=["arn:aws:iam::111122223333:root"])
    ids["routes"] = ec2.create_route_table(VpcId=ids["app"], TagSpecifications=tags("route-table", "app"))["RouteTable"]["RouteTableId"]
    ec2.create_vpc_endpoint(
        VpcId=ids["app"], VpcEndpointType="Interface", ServiceName="com.amazonaws.eu-west-1.ec2", SubnetIds=[ids["subnet"]],
        SecurityGroupIds=[ids["group"]], PrivateDnsEnabled=False, TagSpecifications=tags("vpc-endpoint", "ec2"),
    )
    ec2.create_vpc_endpoint(
        VpcId=ids["app"], VpcEndpointType="Gateway", ServiceName="com.amazonaws.eu-west-1.s3", RouteTableIds=[ids["routes"]],
        TagSpecifications=tags("vpc-endpoint", "s3"),
    )
    ec2.create_route(RouteTableId=ids["routes"], DestinationCidrBlock="10.1.0.0/16", VpcPeeringConnectionId=ids["peering"])
    ec2.create_route(RouteTableId=ids["routes"], DestinationCidrBlock="10.2.0.0/16", TransitGatewayId=ids["hub"])


def make_ipv6(ec2):
    """Makes what IPV6 declares."""
    ids = {}
    ids["vpc"] = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=tags("vpc", "web"))["Vpc"]["VpcId"]
    ec2.modify_vpc_attribute(VpcId=ids["vpc"], EnableDnsHostnames={"Value": False})
    ec2.associate_vpc_cidr_block(VpcId=ids["vpc"], CidrBlock="10.8.0.0/16")
    ec2.associate_vpc_cidr_block(VpcId=ids["vpc"], AmazonProvidedIpv6CidrBlock=True)
    block = ec2.describe_vpcs(VpcIds=[ids["vpc"]])["Vpcs"][0]["Ipv6CidrBlockAssociationSet"][0]["Ipv6CidrBlock"]
    blocks = list(ipaddress.ip_network(block).subnets(new_prefix=64))
    ids["subnet"] = ec2.create_subnet(
        VpcId=ids["vpc"], CidrBlock="10.8.0.0/24", Ipv6CidrBlock=str(blocks[10]), AvailabilityZone="us-west-2a",
        TagSpecifications=tags("subnet", "web-a"),
    )["Subnet"]["SubnetId"]
    ids["outbound"] = ec2.create_egress_only_internet_gateway(
        VpcId=ids["vpc"], TagSpecifications=tags("egress-only-internet-gateway", "web")
    )["EgressOnlyInternetGateway"]["EgressOnlyInternetGatewayId"]
    ids["routes"] = ec2.create_route_table(VpcId=ids["vpc"], TagSpecifications=tags("route-table", "web"))["RouteTable"]["RouteTableId"]
    ec2.create_route(RouteTableId=ids["routes"], DestinationIpv6CidrBlock="::/0", EgressOnlyInternetGatewayId=ids["outbound"])
    return ids


def make_controls(ec2):
    """Makes what CONTROLS declares."""
    ids = {}
    ids["vpc"] = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=tags("vpc", "web"))["Vpc"]["VpcId"]
    ec2.modify_vpc_attribute(VpcId=ids["vpc"], EnableDnsHostnames={"Value": False})
    ids["subnet"] = ec2.create_subnet(
        VpcId=ids["vpc"], CidrBlock="10.0.0.0/24", AvailabilityZone="ap-southeast-2a", TagSpecifications=tags("subnet", "web-a")
    )["Subnet"]["SubnetId"]
    ids["options"] = ec2.create_dhcp_options(
        DhcpConfigurations=[
            {"Key": "domain-name", "Values": ["example.com"]},
            {"Key": "domain-name-servers", "Values": ["10.0.0.2", "10.0.0.3"]},
        ],
    )["DhcpOptions"]["DhcpOptionsId"]
    # moto ignores the tags in the request.
    ec2.create_tags(Resources=[ids["options"]], Tags=tags("dhcp-options", "web")[0]["Tags"])
    ec2.associate_dhcp_options(VpcId=ids["vpc"], DhcpOptionsId=ids["options"])
    ids["acl"] = ec2.create_network_acl(VpcId=ids["vpc"], TagSpecifications=tags("network-acl", "web"))["NetworkAcl"]["NetworkAclId"]
    entry = {"NetworkAclId": ids["acl"], "RuleNumber": 100, "RuleAction": "allow"}
    ec2.create_network_acl_entry(**entry, Egress=False, Protocol="6", CidrBlock="10.0.0.0/8", PortRange={"From": 443, "To": 443})
    ec2.create_network_acl_entry(**entry, Egress=True, Protocol="-1", CidrBlock="0.0.0.0/0")
    filters = [{"Name": "association.subnet-id", "Values": [ids["subnet"]]}]
    associations = ec2.describe_network_acls(Filters=filters)["NetworkAcls"][0]["Associations"]
    association = next(one for one in associations if one["SubnetId"] == ids["subnet"])
    ec2.replace_network_acl_association(AssociationId=association["NetworkAclAssociationId"], NetworkAclId=ids["acl"])
    ids["log"] = ec2.create_flow_logs(
        ResourceIds=[ids["vpc"]], ResourceType="VPC", TrafficType="ALL", LogGroupName="web",
        DeliverLogsPermissionArn="arn:aws:iam::123456789012:role/writer", TagSpecifications=tags("vpc-flow-log", "web"),
    )["FlowLogIds"][0]
    return ids


def make_vpn(ec2):
    """Makes what VPN declares."""
    ids = {}
    ids["vpc"] = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=tags("vpc", "web"))["Vpc"]["VpcId"]
    ec2.modify_vpc_attribute(VpcId=ids["vpc"], EnableDnsHostnames={"Value": False})
    ids["subnet"] = ec2.create_subnet(
        VpcId=ids["vpc"], CidrBlock="10.0.0.0/24", AvailabilityZone="us-east-2a", TagSpecifications=tags("subnet", "web-a")
    )["Subnet"]["SubnetId"]
    ids["office"] = ec2.create_customer_gateway(
        Type="ipsec.1", IpAddress="192.0.2.1", BgpAsn=65010, TagSpecifications=tags("customer-gateway", "office")
    )["CustomerGateway"]["CustomerGatewayId"]
    ids["side"] = ec2.create_vpn_gateway(
        Type="ipsec.1", AmazonSideAsn=64512, TagSpecifications=tags("vpn-gateway", "web")
    )["VpnGateway"]["VpnGatewayId"]
    ec2.attach_vpn_gateway(VpcId=ids["vpc"], VpnGatewayId=ids["side"])
    ids["hub"] = ec2.create_transit_gateway(
        Options={"AmazonSideAsn": 64512, "DefaultRouteTableAssociation": "disable", "DefaultRouteTablePropagation": "disable"},
        TagSpecifications=tags("transit-gateway", "hub"),
    )["TransitGateway"]["TransitGatewayId"]
    for name, gateway in (("side", {"VpnGatewayId": ids["side"]}), ("hub", {"TransitGatewayId": ids["hub"]})):
        ids[f"{name}-link"] = ec2.create_vpn_connection(
            Type="ipsec.1", CustomerGatewayId=ids["office"], **gateway, TagSpecifications=tags("vpn-connection", name)
        )["VpnConnection"]["VpnConnectionId"]
    attachment = ec2.create_transit_gateway_vpc_attachment(TransitGatewayId=ids["hub"], VpcId=ids["vpc"], SubnetIds=[ids["subnet"]])
    ids["attachment"] = attachment["TransitGatewayVpcAttachment"]["TransitGatewayAttachmentId"]
    # moto ignores the tags in the request.
    ec2.create_tags(Resources=[ids["attachment"]], Tags=tags("", "web")[0]["Tags"])
    ids["table"] = ec2.create_transit_gateway_route_table(
        TransitGatewayId=ids["hub"], TagSpecifications=tags("transit-gateway-route-table", "main")
    )["TransitGatewayRouteTable"]["TransitGatewayRouteTableId"]
    place = {"TransitGatewayRouteTableId": ids["table"]}
    ec2.associate_transit_gateway_route_table(**place, TransitGatewayAttachmentId=ids["attachment"])
    ec2.enable_transit_gateway_route_table_propagation(**place, TransitGatewayAttachmentId=ids["attachment"])
    ec2.create_transit_gateway_route(**place, DestinationCidrBlock="10.8.0.0/16", TransitGatewayAttachmentId=ids["attachment"])
    ec2.create_transit_gateway_route(**place, DestinationCidrBlock="10.9.0.0/16", Blackhole=True)
    return ids


def make_images(ec2, ami_name, description):
    """Makes what IMAGES declares."""
    ids = {}
    vpc = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=tags("vpc", "web"))["Vpc"]["VpcId"]
    ec2.modify_vpc_attribute(VpcId=vpc, EnableDnsHostnames={"Value": False})
    subnet = ec2.create_subnet(
        VpcId=vpc, CidrBlock="10.0.0.0/24", AvailabilityZone="eu-central-1a", TagSpecifications=tags("subnet", "web-a")
    )["Subnet"]["SubnetId"]
    group = ec2.create_security_group(
        GroupName="web", Description="web", VpcId=vpc, TagSpecifications=tags("security-group", "web")
    )["GroupId"]
    ids["snapshot"] = make_snapshot(ec2, description)
    ids["image"] = register_image(ec2, ami_name)
    ec2.run_instances(
        ImageId=ids["image"], InstanceType="m7a.large", MinCount=1, MaxCount=1, SubnetId=subnet, SecurityGroupIds=[group],
        TagSpecifications=tags("instance", "web"),
    )
    return ids


def make_snapshot(ec2, description):
    """Makes a snapshot of an empty volume, because moto does not have the EBS direct APIs."""
    volume = ec2.create_volume(AvailabilityZone="eu-central-1a", Size=1)["VolumeId"]
    return ec2.create_snapshot(VolumeId=volume, Description=description, TagSpecifications=tags("snapshot", "web"))["SnapshotId"]


def register_image(ec2, name):
    image = ec2.register_image(Name=name, Architecture="x86_64", VirtualizationType="hvm", BootMode="uefi")["ImageId"]
    # moto ignores the tags in the request.
    ec2.create_tags(Resources=[image], Tags=tags("", "web")[0]["Tags"])
    return image


def write_system(folder):
    """Writes the start of a program and of a kernel for amd64, as test/command_test.sh does."""
    server = folder / "server"
    server.write_bytes(b"\x7fELF\2\1\1" + bytes(9) + b"\2\0\x3e\0")
    server.chmod(0o755)
    kernel = bytearray(1024)
    for offset, data in (
        (0, b"MZ"), (60, b"\x40"), (64, b"PE\0\0\x64\x86\1"), (84, b"\xf0"), (88, b"\x0b\2"), (121, b"\x10\0\0\0\2"),
        (132, b"\3"), (145, b"\x20\0\0\0\2"), (156, b"\x0a"), (196, b"\x10"),
    ):
        kernel[offset : offset + len(data)] = data
    (folder / "kernel").write_bytes(kernel)


class Castor:
    def __init__(self, program, folder, url):
        self.program = str(pathlib.Path(program).resolve())
        self.folder = folder
        self.url = url
        self.write(FILE)

    def write(self, source):
        """Writes the file, with its project."""
        (self.folder / "web.star").write_text('project(name = "shop")\n' + source)

    def write_credentials(self, credentials, secret=None):
        (self.folder / "credentials").write_text(
            "[default]\n"
            f"aws_access_key_id = {credentials['AccessKeyId']}\n"
            f"aws_secret_access_key = {secret or credentials['SecretAccessKey']}\n"
            f"aws_session_token = {credentials['SessionToken']}\n"
        )

    def run(self, *arguments, file="web.star", **variables):
        """Runs castor with the credentials file, or with `variables` in its place."""
        credentials = variables or {"AWS_SHARED_CREDENTIALS_FILE": str(self.folder / "credentials")}
        environment = {"PATH": os.environ["PATH"], "AWS_ENDPOINT_URL": self.url, **credentials}
        dry_run = ["--dry-run", "--root", str(self.folder)] if "apply" in arguments else []
        command = [self.program, *arguments, *dry_run, str(self.folder / file)]
        return subprocess.run(command, env=environment, capture_output=True, text=True, timeout=60)

    def expect(self, status, *texts, command="apply", file="web.star", **variables):
        """Runs the command, and stops when the status differs or a text is not in the output."""
        result = self.run(command, file=file, **variables)
        output = result.stdout + result.stderr
        print(output)
        missing = [text for text in texts if text not in output]
        if result.returncode != status or missing:
            raise SystemExit(f"expected status {status} and {texts}, got status {result.returncode}; not there: {missing}")

    def adopt(self, *arguments):
        """Runs castor adopt with --json, and returns the object of each line, and the code or None."""
        environment = {
            "PATH": os.environ["PATH"],
            "AWS_ENDPOINT_URL": self.url,
            "AWS_SHARED_CREDENTIALS_FILE": str(self.folder / "credentials"),
        }
        command = [self.program, "adopt", "--json", *arguments]
        result = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=300)
        print(result.stdout + result.stderr)
        lines = [json.loads(line) for line in result.stdout.splitlines()]
        code = next((line["text"] for line in lines if line["type"] == "code"), None)
        if (result.returncode == 0) != (code is not None):
            raise SystemExit(f"castor adopt ended with status {result.returncode}")
        # Without --json, the standard output has only the code.
        command.remove("--json")
        as_text = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=300)
        assert as_text.stdout == (code or ""), as_text
        return lines, code

    def read_json(self, command, status=0):
        """Runs the command with --json, and returns the object of each line."""
        result = self.run(command, "--json")
        assert result.returncode == status, result
        return [json.loads(line) for line in result.stdout.splitlines()]


def run(program, folder):
    emulator = Emulator()
    try:
        credentials = emulator.assume_role()
        vpc = emulator.make_account_roles()
        ec2 = emulator.client("ec2", credentials)
        castor = Castor(program, folder, emulator.url)
        check_web_identity(castor)
        emulator.check_signatures()

        castor.write_credentials(credentials, secret="wrong")
        castor.expect(1, "AWS does not accept the credentials")

        castor.write_credentials(credentials)
        check_accounts(castor, vpc)
        castor.write(FILE)
        castor.expect(0, "\n+ 12 new\n")

        ids = make_resources(ec2)
        castor.expect(0, "us-east-1\n\n= 12 unchanged\n")

        ec2.modify_subnet_attribute(SubnetId=ids["subnet"], MapPublicIpOnLaunch={"Value": True})
        ec2.create_tags(Resources=[ids["vpc"]], Tags=[{"Key": "team", "Value": "other"}])
        ec2.delete_volume(VolumeId=ids["volume"])
        ec2.create_vpc(CidrBlock="10.1.0.0/16", TagSpecifications=tags("vpc", "old"))
        ec2.modify_network_interface_attribute(NetworkInterfaceId=ids["interface"], SourceDestCheck={"Value": True})
        castor.expect(
            0,
            "source_dest_check  True → False",
            "map_public_ip_on_launch  True → False",
            'tags.team  "other" → "web"',
            " + aws.volume data  web.star:",
            " ? aws.vpc old  vpc-",
            "= 8 unchanged, ~ 3 to change, + 1 new, ? 1 not declared\n",
        )

        check_projects(castor, ec2, ids["vpc"])

        lines = castor.read_json("apply")
        assert lines[-1].pop("requests") > 0 and lines[-1].pop("seconds_min") == 0, lines
        assert lines[-1] == {"type": "summary", "create": 1, "change": 3, "replace": 0, "same": 8, "different": 3, "missing": 1, "not_compared": 0, "undeclared": 1, "data_sources": 0, "unchecked": 0}, lines
        subnet = next(line for line in lines if line.get("function") == "aws.subnet")
        assert subnet["id"] == ids["subnet"], subnet
        assert subnet["differences"] == [{"field": "map_public_ip_on_launch", "declared": False, "actual": True, "change": "in_place"}], subnet

        clients = [emulator.client(service, credentials, "eu-west-1") for service in ("ec2", "elbv2")]
        compare_connections(castor, *clients)
        compare_ipv6(castor, emulator.client("ec2", credentials, "us-west-2"))
        compare_data_sources(castor, emulator.client("ec2", credentials, "eu-north-1"))
        compare_controls(castor, emulator.client("ec2", credentials, "ap-southeast-2"))
        compare_vpn(castor, emulator.client("ec2", credentials, "us-east-2"))
        compare_images(castor, emulator.client("ec2", credentials, "eu-central-1"))
        adopt_network(castor, emulator.client("ec2", credentials, "ca-central-1"))
    finally:
        emulator.server.stop()


def check_web_identity(castor):
    """Exchanges a token for a role. moto fails on this request, which has no signature, when it checks the signatures."""
    (castor.folder / "token").write_text("example-web-token")
    castor.expect(
        0,
        "source    AWS_WEB_IDENTITY_TOKEN_FILE",
        f"us-east-1  arn:aws:sts::{ACCOUNT}:assumed-role/castor/run-42",
        "1 of 1 region is ready",
        command="identity",
        AWS_WEB_IDENTITY_TOKEN_FILE=str(castor.folder / "token"),
        AWS_ROLE_SESSION_NAME="run-42",
        AWS_ROLE_ARN=f"arn:aws:iam::{ACCOUNT}:role/castor",
    )


def check_accounts(castor, vpc):
    """Assumes the role of each account of ACCOUNTS, and compares each account with what it has."""
    castor.write(ACCOUNTS)
    castor.expect(
        0,
        f"ca-central-1  arn:aws:sts::{ACCOUNT}:assumed-role/production/castor",
        f"ca-central-1  arn:aws:sts::{OTHER_ACCOUNT}:assumed-role/staging/castor",
        "2 of 2 regions are ready",
        command="identity",
    )
    # Only the second account has the VPC.
    castor.expect(0, "= 1 unchanged, + 1 new\n")

    castor.write(ACCOUNTS + REFUSED_ROLE)
    castor.expect(1, "AWS does not let these credentials assume the role", "role      arn:aws:iam::555555555555:role/refused", "castor compared nothing, because 1 of 3 regions is not ready")
    lines = castor.read_json("identity", status=1)
    assert lines[-1] == {"type": "summary", "ready": 2, "failed": 1}, lines
    error = next(line for line in lines if line["type"] == "error")
    assert (error["reason"], error["account"], error["role"]) == ("role_refused", "555555555555", "arn:aws:iam::555555555555:role/refused"), error

    # Without a role, the credentials belong to one account only.
    castor.write('aws.account(name = "staging", id = "444444444444")')
    castor.expect(1, "The credentials belong to another account", f"arn:aws:sts::{ACCOUNT}:assumed-role/castor/castor")


def compare_connections(castor, ec2, elb):
    """Compares CONNECTIONS with what an empty region has, then with the same resources, and then with changed ones."""
    castor.write(CONNECTIONS)
    castor.expect(0, "+ 15 new, · 1 not compared\n")
    ids = make_connections(ec2, elb)
    # moto gives a network load balancer the ARN of an application load balancer, so the endpoint service differs.
    castor.expect(
        0,
        "network_load_balancers  [arn:aws:elasticloadbalancing:",
        "[aws.load_balancer \"app\"]\n",
        "= 14 unchanged, ~ 1 to change, · 1 not compared\n",
    )
    # moto removes the name of the list when the request does not repeat it.
    ec2.modify_managed_prefix_list(
        PrefixListId=ids["offices"], PrefixListName="offices", CurrentVersion=1, RemoveEntries=[{"Cidr": "192.0.2.0/24"}]
    )
    ec2.modify_vpc_endpoint_service_configuration(ServiceId=ids["service"], AcceptanceRequired=False)
    ec2.delete_vpc_peering_connection(VpcPeeringConnectionId=ids["peering"])
    castor.expect(
        0,
        "entries  + 192.0.2.0/24",
        "acceptance_required     False → True",
        " + aws.vpc_peering_connection app-data  web.star:",
        "= 11 unchanged, ~ 3 to change, + 1 new, · 1 not compared\n",
    )


def compare_ipv6(castor, ec2):
    """Compares IPV6 with what an empty region has, then with the same resources, and then with changed ones."""
    castor.write(IPV6)
    castor.expect(0, "\n+ 7 new\n")
    ids = make_ipv6(ec2)
    # moto writes the state of a subnet's block as `{'State': 'associated'}`, so castor sees no block in use.
    castor.expect(
        0,
        "ipv6_cidr_block_index  None → 10",
        "= 6 unchanged, ~ 1 to change\n",
    )
    ec2.modify_subnet_attribute(SubnetId=ids["subnet"], AssignIpv6AddressOnCreation={"Value": True})
    ec2.delete_egress_only_internet_gateway(EgressOnlyInternetGatewayId=ids["outbound"])
    castor.expect(
        0,
        "assign_ipv6_address_on_creation  True → False",
        " + aws.egress_only_internet_gateway web  web.star:",
        "+ 1 new\n",
    )


def compare_vpn(castor, ec2):
    """Compares VPN with what an empty region has, then with the same resources, and then with changed ones."""
    castor.write(VPN)
    castor.expect(0, "\n+ 14 new\n")
    ids = make_vpn(ec2)
    # moto says that each attachment follows the default route table, and it leaves out the attachment of a route.
    castor.expect(
        0,
        "transit_gateway_route_table  ",
        "forces replacement\n",
        "transit_gateway_attachment  None → aws.transit_gateway_attachment \"web\"",
        "= 12 unchanged, ~ 1 to change, ± 1 to replace\n",
    )
    ec2.delete_transit_gateway_route(TransitGatewayRouteTableId=ids["table"], DestinationCidrBlock="10.9.0.0/16")
    ec2.delete_vpn_connection(VpnConnectionId=ids["side-link"])
    castor.expect(0, " + aws.vpn_connection side  web.star:", "= 10 unchanged, ~ 1 to change, ± 1 to replace, + 2 new\n")
    # A connection to the transit gateway, where the file declares the virtual private gateway.
    ec2.create_vpn_connection(
        Type="ipsec.1", CustomerGatewayId=ids["office"], TransitGatewayId=ids["hub"], TagSpecifications=tags("vpn-connection", "side")
    )
    castor.expect(0, f"vpn_gateway  {ids['hub']} → aws.vpn_gateway \"web\"", "= 10 unchanged, ~ 2 to change, ± 1 to replace, + 1 new\n")
    side = next(line for line in castor.read_json("apply") if line.get("function") == "aws.vpn_connection" and line.get("name") == "side")
    declared = {"ref": "aws.vpn_gateway", "name": "web", "account": side["account"], "region": "us-east-2"}
    assert side["differences"] == [{"field": "vpn_gateway", "declared": declared, "actual": ids["hub"], "change": "in_place"}], side


def compare_images(castor, ec2):
    """Compares IMAGES with what an empty region has, then with the same resources, then with an old AMI, and then also with an
    old snapshot."""
    write_system(castor.folder)
    castor.write(IMAGES)
    castor.expect(0, "\n+ 6 new\n")
    show = subprocess.run([castor.program, "show", "--json", str(castor.folder / "web.star")], capture_output=True, text=True, check=True)
    lines = [json.loads(line) for line in show.stdout.splitlines()]
    ami_name = next(line["ami_name"] for line in lines if line.get("function") == "aws.image")
    description = next(line["description"] for line in lines if line.get("function") == "aws.ebs_snapshot")
    ids = make_images(ec2, ami_name, description)
    castor.expect(0, "= 6 unchanged\n")
    ec2.deregister_image(ImageId=ids["image"])
    old_name = "web-" + "0" * 64
    register_image(ec2, old_name)
    # castor skips this one, as a backup of an instance with the same tag.
    register_image(ec2, "A backup")
    castor.expect(
        0,
        f'ami_name  "{old_name}" →',
        f'"{ami_name}"  forces replacement\n',
        "± aws.instance ",
        "= 4 unchanged, ± 2 to replace\n",
    )
    ec2.delete_snapshot(SnapshotId=ids["snapshot"])
    old_description = "sha256:" + "0" * 64
    make_snapshot(ec2, old_description)
    # castor skips this one, as a backup of a volume with the same tag.
    make_snapshot(ec2, "A backup")
    castor.expect(0, f'description  "{old_description}" →', f'"{description}"  forces replacement\n', "= 3 unchanged, ± 3 to replace\n")


def check_projects(castor, ec2, vpc):
    """castor does not see the resources of another project, and refuses a second file with the same project."""
    (castor.folder / "web.star").write_text('project(name = "blog")\n' + FILE)
    castor.expect(0, "\n+ 12 new\n")
    castor.write(FILE)
    # The place of web.star from the folder of the test.
    place = hashlib.sha256(b"web.star").hexdigest()
    ec2.create_tags(Resources=[vpc], Tags=[{"Key": "castor:source", "Value": f"{place}/0"}])
    (castor.folder / "other.star").write_text((castor.folder / "web.star").read_text())
    castor.expect(0, "? 1 not declared\n")
    refused = ["is of the project shop, but its tag castor:source has the path of another file", "The path of this file is other.star", "move it back"]
    castor.expect(1, *refused, file="other.star")
    ec2.delete_tags(Resources=[vpc], Tags=[{"Key": "castor:source"}])


def compare_data_sources(castor, ec2):
    """Declares parts of a VPC that castor only reads."""
    vpc = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=[named("vpc", "shared")])["Vpc"]["VpcId"]
    subnet = ec2.create_subnet(VpcId=vpc, CidrBlock="10.0.1.0/24", AvailabilityZone="eu-north-1b")["Subnet"]["SubnetId"]
    office = ec2.create_security_group(GroupName="office", Description="The office", VpcId=vpc)["GroupId"]
    declare = lambda *values: castor.write(DATA_SOURCES_FILE % values)

    declare("10.0.0.0/16", subnet, office, "10.0.2.0/24")
    castor.expect(0, f' ← aws.data.vpc  {vpc}  {{"Name": "shared"}}', subnet, office, "+ 2 new\n", "← 3 data sources read, 1 check not done")

    # The file is right until castor knows the block of the VPC.
    declare("10.0.0.0/16", subnet, office, "10.9.2.0/24")
    castor.expect(1, "10.9.2.0/24")

    declare("10.1.0.0/16", "subnet-0a1b2c3d4e5f60718", office, "10.1.2.0/24")
    castor.expect(1, "has 10.0.0.0/16, and not 10.1.0.0/16", "No subnet has the ID subnet-0a1b2c3d4e5f60718")

    ec2.create_vpc(CidrBlock="10.2.0.0/16", TagSpecifications=[named("vpc", "shared")])
    declare("10.0.0.0/16", subnet, office, "10.0.2.0/24")
    castor.expect(1, vpc, "2 VPCs")


def named(kind, name):
    return {"ResourceType": kind, "Tags": [{"Key": "Name", "Value": name}]}


def compare_controls(castor, ec2):
    """Compares CONTROLS with what an empty region has, then with the same resources, and then with changed ones."""
    castor.write(CONTROLS)
    castor.expect(0, "\n+ 9 new, · 1 not compared\n")
    ids = make_controls(ec2)
    castor.expect(0, "= 9 unchanged, · 1 not compared\n")
    ec2.replace_network_acl_entry(
        NetworkAclId=ids["acl"], RuleNumber=100, Egress=False, Protocol="17", RuleAction="allow",
        CidrBlock="10.0.0.0/8", PortRange={"From": 443, "To": 444},
    )
    ec2.associate_dhcp_options(VpcId=ids["vpc"], DhcpOptionsId="default")
    ec2.delete_flow_logs(FlowLogIds=[ids["log"]])
    castor.expect(
        0,
        "protocol  \"udp\" → \"tcp\"",
        "to_port   444 → 443",
        "dhcp_options  ",
        " + aws.flow_log web  web.star:",
        "= 6 unchanged, ~ 2 to change, + 1 new, · 1 not compared\n",
    )


def make_unmanaged_network(ec2):
    """Makes a network of each type that castor adopts, without the tags of castor."""
    vpc = ec2.create_vpc(CidrBlock="10.0.0.0/16", TagSpecifications=[named("vpc", "web")])["Vpc"]["VpcId"]
    ec2.associate_vpc_cidr_block(VpcId=vpc, CidrBlock="10.8.0.0/16")
    subnets = [
        ec2.create_subnet(
            VpcId=vpc, CidrBlock=block, AvailabilityZone="ca-central-1a", TagSpecifications=[named("subnet", name)]
        )["Subnet"]["SubnetId"]
        for name, block in (("public", "10.0.0.0/24"), ("private", "10.8.0.0/24"))
    ]
    ec2.modify_subnet_attribute(SubnetId=subnets[0], MapPublicIpOnLaunch={"Value": True})
    gateway = ec2.create_internet_gateway(TagSpecifications=[named("internet-gateway", "web")])["InternetGateway"]["InternetGatewayId"]
    ec2.attach_internet_gateway(VpcId=vpc, InternetGatewayId=gateway)
    outbound = ec2.create_egress_only_internet_gateway(VpcId=vpc)["EgressOnlyInternetGateway"]["EgressOnlyInternetGatewayId"]
    address = ec2.allocate_address(Domain="vpc", TagSpecifications=[named("elastic-ip", "nat")])["AllocationId"]
    nat = ec2.create_nat_gateway(SubnetId=subnets[0], AllocationId=address, TagSpecifications=[named("natgateway", "web")])["NatGateway"]["NatGatewayId"]
    for name, subnet, target in (("public", subnets[0], {"GatewayId": gateway}), ("private", subnets[1], {"NatGatewayId": nat})):
        table = ec2.create_route_table(VpcId=vpc, TagSpecifications=[named("route-table", name)])["RouteTable"]["RouteTableId"]
        ec2.create_route(RouteTableId=table, DestinationCidrBlock="0.0.0.0/0", **target)
        ec2.associate_route_table(RouteTableId=table, SubnetId=subnet)
    ec2.create_route(RouteTableId=table, DestinationIpv6CidrBlock="::/0", EgressOnlyInternetGatewayId=outbound)
    web = ec2.create_security_group(GroupName="web", Description="Web servers", VpcId=vpc)["GroupId"]
    database = ec2.create_security_group(GroupName="database", Description="Database", VpcId=vpc)["GroupId"]
    ec2.authorize_security_group_ingress(GroupId=web, IpPermissions=[
        {"IpProtocol": "tcp", "FromPort": 443, "ToPort": 443, "IpRanges": [{"CidrIp": "0.0.0.0/0", "Description": "HTTPS"}]},
    ])
    ec2.authorize_security_group_ingress(GroupId=database, IpPermissions=[
        {"IpProtocol": "tcp", "FromPort": 5432, "ToPort": 5432, "UserIdGroupPairs": [{"GroupId": web}]},
    ])
    return vpc


def adopt_network(castor, ec2):
    """Adopts a network, and compares the file with it: only the tags of castor are missing."""
    vpc = make_unmanaged_network(ec2)
    lines, source = castor.adopt("--region", "ca-central-1", "--account-name", "production", "--project", "shop")
    print(source)
    left_out = {line["reason"] for line in lines if line["type"] == "left_out"}
    assert left_out == {"default_vpc", "main_route_table", "default_security_group"}, lines
    (castor.folder / "web.star").write_text(source)
    differences = [difference["field"] for line in castor.read_json("apply") for difference in line.get("differences", [])]
    assert differences and set(differences) == {"castor:project", "castor:name"}, differences

    # A VPC alone, and a second run that finds the same.
    lines, again = castor.adopt("--vpc", vpc, "--region", "ca-central-1", "--account-name", "production", "--project", "shop")
    assert again == source, again

    # The code must be for the account of the credentials.
    lines, code = castor.adopt("--vpc", vpc, "--account", "222222222222")
    assert code is None and lines == [{"type": "error", "kind": "adopt", "message": f"the credentials belong to the account {ACCOUNT}, and --account gives 222222222222. Use credentials of that account"}], lines

    # One subnet, which looks up its VPC.
    subnet = ec2.describe_subnets(Filters=[{"Name": "vpc-id", "Values": [vpc]}])["Subnets"][0]["SubnetId"]
    lines, code = castor.adopt("--id", subnet, "--region", "ca-central-1")
    assert [line["id"] for line in lines if line["type"] == "adopted"] == [subnet], lines
    assert [line["id"] for line in lines if line["type"] == "looked_up"] == [vpc], lines
    castor.write(code)
    differences = [difference["field"] for line in castor.read_json("apply") for difference in line.get("differences", [])]
    assert differences == ["castor:project", "castor:name"], differences


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    with tempfile.TemporaryDirectory() as path:
        run(sys.argv[1], pathlib.Path(path))
    print("castor agrees with moto")
