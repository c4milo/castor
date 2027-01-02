# /// script
# requires-python = ">=3.10"
# dependencies = ["moto[server,ec2,elbv2,iam,sts]==5.2.7"]
# ///
"""Runs `castor apply` for a disk image and its AMI with moto, an emulator of AWS, and compares the blocks with the disk that
`castor build` writes.

Usage: uv run test/ami_emulator_test.py zig-out/bin/castor

`zig build test` does not run it, because it needs Python and moto. It sends nothing to AWS. moto differs from AWS here, so a
proxy corrects it: a snapshot is pending until CompleteSnapshot, and an AMI gets the tags of its request.
"""

import http.client
import http.server
import json
import os
import pathlib
import re
import signal
import subprocess
import sys
import tempfile
import threading
import time
import urllib.parse

from apply_emulator_test import Castor
from emulator_test import ACCOUNT, Emulator

BLOCK = 512 * 1024
TEST_KEYS = pathlib.Path(__file__).parent.parent / "src" / "boot"
SOURCE = f"""
project(name = "ami")
region = aws.region(account = aws.account(name = "test", id = "{ACCOUNT}"), name = "us-east-1")
web = oci_image(name = "web", files = {{"/bin/web": "web"}}, architecture = "amd64", entrypoint = ["/bin/web"])
disk = disk_image(name = "web", image = web, kernel = "kernel", certificate = "certificate.pem")
snapshot = aws.ebs_snapshot(name = "web", region = region, disk_image = disk, tags = {{"team": "web"}})
aws.image(name = "web", snapshot = snapshot, uefi_data = "uefi_data")
"""


class Proxy(http.server.BaseHTTPRequestHandler):
    """Passes each request to moto."""

    protocol_version = "HTTP/1.1"
    moto = ""
    ec2 = None
    # The blocks of each snapshot, by their index.
    blocks = {}
    completed = set()
    # The path or the action whose next answer does not reach castor.
    lost = None
    # Each block waits this long, and the event says that one arrived.
    delay = 0.0
    block_arrived = threading.Event()

    def log_message(self, *_):
        pass

    def forward(self):
        body = self.rfile.read(int(self.headers.get("content-length", 0)))
        # urllib would add a content type to a block, and moto then does not know the request.
        connection = http.client.HTTPConnection(urllib.parse.urlsplit(Proxy.moto).netloc, timeout=60)
        connection.request(self.command, self.path, body, dict(self.headers.items()))
        with connection.getresponse() as response:
            status, answer = response.status, response.read()
        connection.close()
        if self.path == "/":
            action, answer = self.correct_ec2(urllib.parse.parse_qs(body.decode()), status, answer)
        else:
            action = self.keep_snapshot(self.path, body, status)
        if action == Proxy.lost:
            Proxy.lost = None
            self.close_connection = True
            return
        self.send_response(status)
        self.send_header("content-length", str(len(answer)))
        self.end_headers()
        self.wfile.write(answer)

    do_POST = do_PUT = forward

    def keep_snapshot(self, path, body, status):
        """Keeps what moto accepted, and returns the name of the operation."""
        assert status < 300, (path, status)
        if block := re.fullmatch(r"/snapshots/(snap-\w+)/blocks/(\d+)", path):
            assert len(body) == BLOCK and self.headers["x-amz-content-sha256"] == "UNSIGNED-PAYLOAD", len(body)
            Proxy.blocks.setdefault(block[1], {})[int(block[2])] = body
            Proxy.block_arrived.set()
            time.sleep(Proxy.delay)
            return "PutSnapshotBlock"
        if complete := re.fullmatch(r"/snapshots/completion/(snap-\w+)", path):
            assert int(self.headers["x-amz-ChangedBlocksCount"]) == len(Proxy.blocks[complete[1]])
            Proxy.completed.add(complete[1])
            return "CompleteSnapshot"
        return "StartSnapshot"

    def correct_ec2(self, form, status, answer):
        action = form["Action"][0]
        if action == "DescribeSnapshots" and not any(snapshot.encode() in answer for snapshot in Proxy.completed):
            answer = answer.replace(b"<status>completed</status>", b"<status>pending</status>")
        if action == "RegisterImage" and status == 200:
            image = re.search(rb"<imageId>(ami-\w+)</imageId>", answer)[1].decode()
            keys = sorted(key for key in form if re.fullmatch(r"TagSpecification\.1\.Tag\.\d+\.Key", key))
            Proxy.ec2.create_tags(Resources=[image], Tags=[{"Key": form[key][0], "Value": form[key.removesuffix("Key") + "Value"][0]} for key in keys])
        return action, answer


def write_files(folder):
    """Writes a file for an AMI with a small kernel and program. test/command_test.sh says what each byte of the kernel is."""
    kernel = bytearray(1024)
    for offset, data in {0: b"MZ", 60: b"\x40", 64: b"PE\0\0\x64\x86\x01", 84: b"\xf0", 88: b"\x0b\x02", 121: b"\x10\0\0\0\x02", 132: b"\x03", 145: b"\x20\0\0\0\x02", 156: b"\x0a", 196: b"\x10"}.items():
        kernel[offset : offset + len(data)] = data
    (folder / "kernel").write_bytes(kernel)
    (folder / "web").write_bytes(b"\x7fELF\x02\x01\x01" + bytes(9) + b"\x02\0\x3e\0")
    (folder / "web").chmod(0o755)
    (folder / "certificate.pem").write_bytes((TEST_KEYS / "test_certificate.pem").read_bytes())
    (folder / "uefi_data").write_text("QU1aTg==\n")
    (folder / "network.star").write_text(SOURCE)


def expect_disk(castor, folder, snapshot):
    """Compares the blocks of a snapshot with the disk of `castor build`."""
    subprocess.run([castor.command[0], "build", "--secure-boot-key", str(TEST_KEYS / "test_key.pem"), str(castor.file), str(folder / "out")], check=True, stdout=subprocess.DEVNULL)
    blocks = Proxy.blocks[snapshot]
    with open(folder / "out" / "web.img", "rb") as disk:
        index = 0
        while expected := disk.read(BLOCK):
            assert expected == blocks.get(index, bytes(BLOCK)), index
            assert (index in blocks) == any(expected), index
            index += 1
    assert index == 2048, index


def run(program, folder):
    emulator = Emulator()
    Proxy.moto = emulator.url
    server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Proxy)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        credentials = emulator.assume_role()
        Proxy.ec2 = ec2 = emulator.client("ec2", credentials, "us-east-1")
        castor = Castor(program, folder, f"http://127.0.0.1:{server.server_port}", credentials)
        temporary = folder / "temporary"
        temporary.mkdir()
        castor.environment["TMPDIR"] = str(temporary)
        write_files(folder)
        key = ["--secure-boot-key", str(TEST_KEYS / "test_key.pem")]
        castor.expect(1, "castor: cannot apply: web.img needs the private key of the certificate")
        line = json.loads(castor.expect(1, options=["--json"]))
        assert (line["type"], line["kind"]) == ("error", "apply") and "--secure-boot-key" in line["message"], line
        assert not Proxy.blocks
        # Ctrl-C ends the upload, and the next run sends the whole disk again.
        Proxy.delay = 0.5
        process = castor.start(*key)
        assert Proxy.block_arrived.wait(60)
        process.send_signal(signal.SIGINT)
        castor.finish(process, 1, "castor: stopping", "The snapshot does not have the whole disk. The next castor apply sends the whole disk")
        Proxy.delay = 0.0
        castor.expect(0, "= 1 unchanged, + 1 new", "1 resource of an earlier run is not ready yet. castor apply finishes it", options=["--dry-run"])
        Proxy.lost = "CompleteSnapshot"
        castor.expect(0, "castor: building 1 disk image", "1 to finish", "✓ aws.ebs_snapshot web", "✓ aws.image web", "\n1 created, 1 ready\n", options=key)
        assert Proxy.lost is None
        snapshots = list(Proxy.blocks)
        assert len(snapshots) == 1, snapshots
        expect_disk(castor, folder, snapshots[0])
        image = ec2.describe_images(Filters=[{"Name": "tag:castor:name", "Values": ["web"]}])["Images"]
        assert len(image) == 1 and image[0]["Name"].startswith("web-"), image
        # Without a snapshot to send, castor needs no key.
        castor.expect(0, f"= aws.ebs_snapshot web  unchanged      0s  {snapshots[0]}\n", f"= aws.image web         unchanged      0s  {image[0]['ImageId']}\n", "0 created, 2 unchanged\n")
        castor.expect(0, "= 2 unchanged", options=["--dry-run"])
        assert os.listdir(temporary) == [], os.listdir(temporary)
        (folder / "web").write_bytes((folder / "web").read_bytes() + b"\0")
        castor.expect(1, "aws.ebs_snapshot web (network.star:6) needs a replacement, and castor cannot do that yet", options=key)
    finally:
        server.shutdown()
        emulator.server.stop()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as folder:
        run(sys.argv[1], pathlib.Path(folder).resolve())
    print("castor apply made the AMI that the file declares")
