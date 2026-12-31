# /// script
# requires-python = ">=3.10"
# dependencies = ["moto[server,ec2,iam,sts]==5.2.7"]
# ///
"""Runs `castor compare` with moto, an emulator of AWS that checks the signature of each request.

Usage: uv run test/emulator_test.py zig-out/bin/castor

`zig build test` does not run it, because it needs Python and moto. It sends nothing to AWS.
"""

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
REGION = "us-east-1"
FILE = """
production = aws_account(name = "production", id = "123456789012")
region = aws_region(account = production, name = "us-east-1")
web = aws_vpc(name = "web", region = region, cidr_block = "10.0.0.0/16", tags = {"team": "web"})
subnet = aws_subnet(name = "web-a", vpc = web, cidr_block = "10.0.0.0/24", availability_zone = "us-east-1a")
gateway = aws_internet_gateway(name = "web", region = region)
attachment = aws_vpc_gateway_attachment(vpc = web, internet_gateway = gateway)
group = aws_security_group(
    name = "web",
    vpc = web,
    description = "web",
    ingress = [Ingress(from_port = 443, to_port = 443, cidr_ip = "0.0.0.0/0")],
    egress = [Egress(cidr_ip = "0.0.0.0/0")],
)
aws_eip(name = "web", region = region)
server = aws_instance(
    name = "server",
    subnet = subnet,
    image_id = "ami-0123456789abcdef0",
    instance_type = "m7a.large",
    security_groups = [group],
)
router = aws_network_interface(
    name = "router",
    subnet = subnet,
    security_groups = [group],
    description = "Router",
    private_ip_address = "10.0.0.10",
    source_dest_check = False,
)
# moto ignores a request that changes `DeleteOnTermination`, so this file has the value that moto gives.
aws_network_interface_attachment(network_interface = router, instance = server, device_index = 1, delete_on_termination = False)
public = aws_eip(name = "router", region = region)
aws_eip_association(eip = public, network_interface = router)
aws_volume(name = "data", region = region, availability_zone = "us-east-1a", size = 10)
"""


class Emulator:
    def __init__(self):
        logging.getLogger("werkzeug").setLevel(logging.ERROR)
        self.server = ThreadedMotoServer("127.0.0.1", 0, verbose=False)
        self.server.start()
        self.url = "http://{}:{}".format(*self.server.get_host_and_port())

    def client(self, service, credentials=None):
        keys = credentials or {"AccessKeyId": "AKIAEXAMPLE", "SecretAccessKey": "example", "SessionToken": None}
        return boto3.client(
            service,
            endpoint_url=self.url,
            region_name=REGION,
            aws_access_key_id=keys["AccessKeyId"],
            aws_secret_access_key=keys["SecretAccessKey"],
            aws_session_token=keys["SessionToken"],
            config=Config(retries={"max_attempts": 1}),
        )

    def assume_role(self):
        """Makes a role that can use EC2, and returns temporary credentials for it."""
        iam = self.client("iam")
        trust = {"Effect": "Allow", "Principal": {"AWS": "*"}, "Action": "sts:AssumeRole"}
        allowed = {"Effect": "Allow", "Action": "ec2:*", "Resource": "*"}
        iam.create_role(RoleName="castor", AssumeRolePolicyDocument=policy(trust))
        iam.put_role_policy(RoleName="castor", PolicyName="ec2", PolicyDocument=policy(allowed))
        arn = f"arn:aws:iam::{ACCOUNT}:role/castor"
        return self.client("sts").assume_role(RoleArn=arn, RoleSessionName="castor")["Credentials"]

    def check_signatures(self):
        """From now on, moto refuses a request with a wrong signature."""
        url = self.url + "/moto-api/reset-auth"
        urllib.request.urlopen(urllib.request.Request(url, data=b"0", headers={"Content-Type": "text/plain"}))


def policy(statement):
    return json.dumps({"Version": "2012-10-17", "Statement": [statement]})


def tags(kind, name, **others):
    pairs = {"Name": name, "castor:name": name, **others}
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


class Castor:
    def __init__(self, program, folder, url):
        self.program = str(pathlib.Path(program).resolve())
        self.folder = folder
        self.url = url
        (folder / "web.star").write_text(FILE)

    def write_credentials(self, credentials, secret=None):
        (self.folder / "credentials").write_text(
            "[default]\n"
            f"aws_access_key_id = {credentials['AccessKeyId']}\n"
            f"aws_secret_access_key = {secret or credentials['SecretAccessKey']}\n"
            f"aws_session_token = {credentials['SessionToken']}\n"
        )

    def expect(self, status, *texts):
        """Compares, and checks the exit status and that the output has each text."""
        environment = {
            "PATH": os.environ["PATH"],
            "AWS_ENDPOINT_URL": self.url,
            "AWS_SHARED_CREDENTIALS_FILE": str(self.folder / "credentials"),
        }
        command = [self.program, "compare", str(self.folder / "web.star")]
        result = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=60)
        output = result.stdout + result.stderr
        print(output)
        missing = [text for text in texts if text not in output]
        if result.returncode != status or missing:
            raise SystemExit(f"expected status {status} and {texts}, got status {result.returncode}; not there: {missing}")

    def compare_as_json(self):
        """Compares with --json, and returns the object of each line."""
        environment = {
            "PATH": os.environ["PATH"],
            "AWS_ENDPOINT_URL": self.url,
            "AWS_SHARED_CREDENTIALS_FILE": str(self.folder / "credentials"),
        }
        command = [self.program, "compare", "--json", str(self.folder / "web.star")]
        result = subprocess.run(command, env=environment, capture_output=True, text=True, timeout=60, check=True)
        return [json.loads(line) for line in result.stdout.splitlines()]


def run(program, folder):
    emulator = Emulator()
    try:
        credentials = emulator.assume_role()
        ec2 = emulator.client("ec2", credentials)
        emulator.check_signatures()
        castor = Castor(program, folder, emulator.url)

        castor.write_credentials(credentials, secret="wrong")
        # moto writes this error in another form than EC2, so castor has only its status.
        castor.expect(1, "the emulator answered with the status 401\n")

        castor.write_credentials(credentials)
        castor.expect(0, "0 the same, 0 different, 12 missing")

        ids = make_resources(ec2)
        castor.expect(0, "12 the same, 0 different, 0 missing, 0 not compared, 0 not declared")

        ec2.modify_subnet_attribute(SubnetId=ids["subnet"], MapPublicIpOnLaunch={"Value": True})
        ec2.create_tags(Resources=[ids["vpc"]], Tags=[{"Key": "team", "Value": "other"}])
        ec2.delete_volume(VolumeId=ids["volume"])
        ec2.create_vpc(CidrBlock="10.1.0.0/16", TagSpecifications=tags("vpc", "old"))
        ec2.modify_network_interface_attribute(NetworkInterfaceId=ids["interface"], SourceDestCheck={"Value": True})
        castor.expect(
            0,
            "source_dest_check: AWS can change it\n        file: False\n        AWS:  True",
            "map_public_ip_on_launch: AWS can change it\n        file: False\n        AWS:  True",
            'file: {"team": "web"}\n        AWS:  {"team": "other"}',
            'aws_volume "data"',
            'aws_vpc "old" is vpc-',
            "8 the same, 3 different, 1 missing, 0 not compared, 1 not declared",
        )

        lines = castor.compare_as_json()
        assert lines[-1] == {"type": "summary", "same": 8, "different": 3, "missing": 1, "not_compared": 0, "undeclared": 1}, lines
        subnet = next(line for line in lines if line.get("function") == "aws_subnet")
        assert subnet["id"] == ids["subnet"], subnet
        assert subnet["differences"] == [{"field": "map_public_ip_on_launch", "declared": False, "actual": True, "change": "in_place"}], subnet
    finally:
        emulator.server.stop()


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    with tempfile.TemporaryDirectory() as path:
        run(sys.argv[1], pathlib.Path(path))
    print("castor compare agrees with moto")
