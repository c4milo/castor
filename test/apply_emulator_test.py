# /// script
# requires-python = ">=3.10"
# dependencies = ["moto[server,ec2,elbv2,iam,sts]==5.2.7"]
# ///
"""Runs `castor apply` with moto, an emulator of AWS. A proxy between the two loses an answer, or makes a NAT gateway slow.

Usage: uv run test/apply_emulator_test.py zig-out/bin/castor

`zig build test` does not run it, because it needs Python and moto. It sends nothing to AWS.
"""

import http.server
import json
import os
import pathlib
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request

from emulator_test import ACCOUNT, Emulator

EXAMPLE = pathlib.Path(__file__).parent.parent / "examples" / "network_base.star"
CREATED = 11
# It ignores a proxy in the environment, so that the requests stay on this computer.
DIRECT = urllib.request.build_opener(urllib.request.ProxyHandler({}))


class Proxy(http.server.BaseHTTPRequestHandler):
    """Passes each request to moto."""

    protocol_version = "HTTP/1.1"
    moto = ""
    # The action whose next answer does not reach castor.
    lost_action = None
    is_gateway_slow = False
    gateway_asked = threading.Event()
    # Without it, castor waits for the state of a gateway that is still pending.
    may_answer = threading.Event()
    may_answer.set()

    def log_message(self, *_):
        pass

    def do_POST(self):
        body = self.rfile.read(int(self.headers["content-length"]))
        request = urllib.request.Request(Proxy.moto, body, dict(self.headers.items()))
        try:
            with DIRECT.open(request) as response:
                status, answer = response.status, response.read()
        except urllib.error.HTTPError as error:
            status, answer = error.code, error.read()
        action = body.decode().split("&")[0].removeprefix("Action=")
        if action == Proxy.lost_action:
            Proxy.lost_action = None
            self.close_connection = True
            return
        if action == "DescribeNatGateways" and Proxy.is_gateway_slow:
            answer = answer.replace(b"<state>available</state>", b"<state>pending</state>")
            if b"pending" in answer:
                Proxy.gateway_asked.set()
                Proxy.may_answer.wait(60)
        self.send_response(status)
        self.send_header("content-type", "text/xml")
        self.send_header("content-length", str(len(answer)))
        self.end_headers()
        self.wfile.write(answer)


class Castor:
    def __init__(self, program, folder, url, credentials):
        self.command = [str(pathlib.Path(program).resolve()), "apply", "--root", str(folder)]
        self.file = folder / "network.star"
        self.environment = {
            "PATH": os.environ["PATH"],
            "AWS_ENDPOINT_URL": url,
            "AWS_ACCESS_KEY_ID": credentials["AccessKeyId"],
            "AWS_SECRET_ACCESS_KEY": credentials["SecretAccessKey"],
            "AWS_SESSION_TOKEN": credentials["SessionToken"],
        }

    def write(self, region, old="", new=""):
        """Writes the example for another region, with one text replaced."""
        source = EXAMPLE.read_text().replace("222222222222", ACCOUNT).replace("us-east-1", region)
        assert old in source, old
        self.file.write_text(source.replace(old, new) if old else source)

    def start(self, *options, before=()):
        return subprocess.Popen([*before, *self.command, *options, str(self.file)], env=self.environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)

    def expect(self, status, *texts, options=()):
        """Runs castor, and returns its standard output. Stops when the status differs or a text is not there."""
        return self.finish(self.start(*options), status, *texts)

    def finish(self, process, status, *texts):
        output, errors = process.communicate(timeout=150)
        print(output + errors)
        missing = [text for text in texts if text not in output + errors]
        if process.returncode != status or missing:
            raise SystemExit(f"expected status {status} and {texts}, got status {process.returncode}; not there: {missing}")
        return output


def count(ec2):
    """The number of resources that the example makes, by type."""
    tag = [{"Name": "tag:castor:project", "Values": ["network-base"]}]
    return {
        "vpcs": len(ec2.describe_vpcs(Filters=tag)["Vpcs"]),
        "gateways": len(ec2.describe_internet_gateways(Filters=tag)["InternetGateways"]),
        "subnets": len(ec2.describe_subnets(Filters=tag)["Subnets"]),
        "addresses": len(ec2.describe_addresses(Filters=tag)["Addresses"]),
        "nat_gateways": len(ec2.describe_nat_gateways(Filters=tag)["NatGateways"]),
    }


ALL = {"vpcs": 1, "gateways": 1, "subnets": 4, "addresses": 2, "nat_gateways": 2}


def create_all(castor, ec2):
    castor.write("us-east-1")
    castor.expect(0, f"{CREATED} to create", "✓ aws.nat_gateway nat-a", f"\n{CREATED} created\n")
    assert count(ec2) == ALL, count(ec2)
    vpc = ec2.describe_vpcs(Filters=[{"Name": "tag:castor:name", "Values": ["base"]}])["Vpcs"][0]
    assert {tag["Key"] for tag in vpc["Tags"]} == {"castor:project", "castor:name", "castor:source"}, vpc
    assert ec2.describe_vpc_attribute(VpcId=vpc["VpcId"], Attribute="enableDnsHostnames")["EnableDnsHostnames"]["Value"]
    subnets = ec2.describe_subnets(Filters=[{"Name": "vpc-id", "Values": [vpc["VpcId"]]}])["Subnets"]
    assert sorted((subnet["CidrBlock"], subnet["MapPublicIpOnLaunch"]) for subnet in subnets) == [
        ("10.20.0.0/20", True), ("10.20.16.0/20", True), ("10.20.32.0/20", False), ("10.20.48.0/20", False),
    ], subnets
    output = castor.expect(0, "us-east-1\n\n= aws.vpc base ", f"\n\n0 created, {CREATED} unchanged\n")
    assert output.count("\n= ") + output.startswith("= ") == CREATED and vpc["VpcId"] in output, output
    process = subprocess.run([*castor.command, str(castor.file)], env=castor.environment, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=150)
    assert process.stdout.endswith(output) and process.stdout.count(vpc["VpcId"]) == 1, process.stdout
    castor.expect(0, f"= {CREATED} unchanged", options=["--dry-run"])
    castor.write("us-east-1", "enable_dns_hostnames = True", "enable_dns_hostnames = False")
    castor.expect(1, "aws.vpc base (network.star:14) needs a change, and castor cannot do that yet")
    castor.write("us-east-1", "10.20.0.0/16", "10.30.0.0/16")
    castor.expect(1, "aws.vpc base (network.star:14) needs a replacement, and castor cannot do that yet")
    assert count(ec2) == ALL, count(ec2)


def refuse_one(castor, ec2):
    """AWS refuses a subnet, and castor creates all that does not need it."""
    castor.write("us-west-2")
    source = castor.file.read_text()
    castor.file.write_text(source[: source.index("gateway = ")])
    castor.expect(0, "1 created\n")
    vpc = ec2.describe_vpcs(Filters=[{"Name": "tag:castor:name", "Values": ["base"]}])["Vpcs"][0]["VpcId"]
    ec2.create_subnet(VpcId=vpc, CidrBlock="10.20.0.0/20")
    castor.write("us-west-2")
    lines = [json.loads(line) for line in castor.expect(1, options=["--json"]).splitlines()]
    assert lines[-1] == {"type": "summary", "created": 8, "ready": 0, "failed": 1, "skipped": 1, "stopped": 0, "not_created": 0, "same": 1, "undeclared": 0}, lines
    failed = next(line for line in lines if line.get("status") == "failed")
    assert (failed["name"], failed["id"], failed["code"]) == ("public-a", None, "InvalidSubnet.Conflict"), failed
    skipped = next(line for line in lines if line.get("status") == "skipped")
    assert (skipped["name"], skipped["needs"]["name"]) == ("nat-a", "public-a"), skipped


def lose_answers(castor, ec2):
    """castor finds the resource of a create that got no answer, and makes no second one."""
    castor.write("eu-west-1")
    Proxy.lost_action = "CreateVpc"
    castor.expect(0, f"\n{CREATED} created\n")
    assert Proxy.lost_action is None
    assert count(ec2) == ALL, count(ec2)


def stop_and_go_on(castor, ec2):
    """A signal stops castor, and the next run waits for the gateways that AWS still makes."""
    castor.write("eu-central-1")
    Proxy.gateway_asked.clear()
    Proxy.is_gateway_slow = True
    process = castor.start()
    assert Proxy.gateway_asked.wait(60)
    process.send_signal(signal.SIGINT)
    castor.finish(process, 1, "castor: stopping", "stopped", "AWS still makes it. The next castor apply waits for it")
    Proxy.gateway_asked.clear()
    process = castor.start()
    assert Proxy.gateway_asked.wait(60)
    Proxy.is_gateway_slow = False
    castor.finish(process, 0, "to finish", "ready", "unchanged\n")
    assert count(ec2) == ALL, count(ec2)


def refuse_second_run(castor, ec2):
    """Only one castor works on a project. A crash frees the lock, and the next run goes on."""
    castor.write("eu-west-2")
    Proxy.gateway_asked.clear()
    Proxy.is_gateway_slow = True
    process = castor.start()
    assert Proxy.gateway_asked.wait(60)
    castor.expect(1, "castor: cannot apply: another castor apply works on the project network-base. Wait until it ends")
    castor.expect(0, options=["--dry-run"])
    process.kill()
    process.communicate()
    Proxy.is_gateway_slow = False
    castor.expect(0, " unchanged\n")
    assert count(ec2) == ALL, count(ec2)
    state = json.loads((castor.file.parent / ".castor/projects/network-base/creates.json").read_text())
    # They stay open for 3 minutes.
    assert sum(create["region"] == "eu-west-2" for create in state["open_creates"]) == CREATED, state


def close_terminal(castor, ec2):
    """SIGHUP stops castor like Ctrl-C, also when it comes twice. With nohup, castor goes on."""
    castor.write("ap-south-1")
    Proxy.gateway_asked.clear()
    Proxy.is_gateway_slow = True
    # castor must still run when the second signal comes.
    Proxy.may_answer.clear()
    process = castor.start()
    assert Proxy.gateway_asked.wait(60)
    process.send_signal(signal.SIGHUP)
    # Two signals that wait at the same time become one.
    time.sleep(0.5)
    process.send_signal(signal.SIGHUP)
    time.sleep(0.5)
    assert process.poll() is None, "the second SIGHUP ended castor"
    Proxy.may_answer.set()
    castor.finish(process, 1, "castor: stopping", "AWS still makes it. The next castor apply waits for it")
    Proxy.gateway_asked.clear()
    process = castor.start(before=["nohup"])
    assert Proxy.gateway_asked.wait(60)
    process.send_signal(signal.SIGHUP)
    Proxy.is_gateway_slow = False
    castor.finish(process, 0, "ready", "unchanged\n")
    assert count(ec2) == ALL, count(ec2)


def run(program, folder):
    emulator = Emulator()
    Proxy.moto = emulator.url
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Proxy)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        credentials = emulator.assume_role()
        castor = Castor(program, folder, f"http://127.0.0.1:{server.server_port}", credentials)
        for check, region in ((create_all, "us-east-1"), (refuse_one, "us-west-2"), (lose_answers, "eu-west-1"), (stop_and_go_on, "eu-central-1"), (close_terminal, "ap-south-1"), (refuse_second_run, "eu-west-2")):
            check(castor, emulator.client("ec2", credentials, region))
    finally:
        server.shutdown()
        emulator.server.stop()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        run(sys.argv[1], pathlib.Path(folder))
    print("castor apply did what the files declare")
