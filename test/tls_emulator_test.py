# /// script
# requires-python = ">=3.13"
# dependencies = ["moto[server,ec2,iam,sts]==5.2.7"]
# ///
"""Runs `castor identity` with moto over TLS, to test the root certificates and AWS_CA_BUNDLE.

Usage: uv run test/tls_emulator_test.py zig-out/bin/castor

It needs the program openssl, and a Python with OpenSSL 3.5 or later, for the post-quantum key exchange. `zig build test` does
not run it, because it needs Python and moto. It sends nothing to AWS.
"""

import json
import os
import pathlib
import ssl
import subprocess
import sys
import tempfile
import threading

ACCOUNT = "123456789012"
os.environ["MOTO_ACCOUNT_ID"] = ACCOUNT

from moto.server import DomainDispatcherApplication, create_backend_app  # noqa: E402
from werkzeug.serving import make_server  # noqa: E402

CERTIFICATES = pathlib.Path(__file__).resolve().parent.parent / "src/io/test_tls"
FILE = """
project(name = "shop")
production = aws.account(name = "production", id = "123456789012")
region = aws.region(account = production, name = "us-east-1")
aws.vpc(name = "web", region = region, cidr_block = "10.0.0.0/16")
"""


def start_server(certificate, **options):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(CERTIFICATES / certificate, CERTIFICATES / "key.pem")
    for name, value in options.items():
        setattr(context, name, value)
    server = make_server("127.0.0.1", 0, DomainDispatcherApplication(create_backend_app), threaded=True, ssl_context=context)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    return server.port


def identity(castor, folder, url, bundle=None):
    """Returns the status, and the reason and the message of the error, if there is one."""
    variables = {"AWS_ENDPOINT_URL": url, "AWS_ACCESS_KEY_ID": "test", "AWS_SECRET_ACCESS_KEY": "test", "AWS_SESSION_TOKEN": "test"}
    if bundle is not None:
        variables["AWS_CA_BUNDLE"] = str(bundle)
    result = subprocess.run([castor, "identity", "--json", "web.star"], cwd=folder, env=variables, capture_output=True, text=True, timeout=60)
    errors = [line for line in map(json.loads, (result.stdout + result.stderr).splitlines()) if line["type"] == "error"]
    print(url, bundle, result.returncode, [line["message"] for line in errors])
    return (result.returncode, errors[0]["reason"] if errors else None, errors[0]["message"] if errors else "")


def run(castor, folder):
    (folder / "web.star").write_text(FILE)
    (folder / "no_certificate.pem").write_text("x")
    plain = folder / "plain.pem"
    subprocess.run(["openssl", "req", "-x509", "-key", CERTIFICATES / "key.pem", "-out", plain, "-subj", "/CN=localhost", "-addext", "subjectAltName=DNS:localhost", "-addext", "basicConstraints=critical,CA:FALSE", "-addext", "keyUsage=critical,digitalSignature", "-addext", "extendedKeyUsage=serverAuth"], check=True)
    root = CERTIFICATES / "root.pem"
    port = start_server("server.pem")
    url = f"https://localhost:{port}"
    assert identity(castor, folder, url, root) == (0, None, "")
    for other_url, bundle, reason, words in (
        (url, None, "tls_failed", "does not trust"),
        # It signs itself. A server certificate has CA:FALSE, and a root needs CA:TRUE.
        (f"https://localhost:{start_server(plain)}", plain, "tls_failed", "cannot use the certificate"),
        # An empty variable is the same as none.
        (url, "", "tls_failed", "does not trust"),
        (url, CERTIFICATES / "other_root.pem", "tls_failed", "does not trust"),
        (url, CERTIFICATES / "expired_root.pem", "tls_failed", "of its authority has expired"),
        (url, CERTIFICATES / "no_key_usage_root.pem", "tls_failed", "cannot use the certificate"),
        (url, CERTIFICATES / "version_1_root.pem", "tls_failed", "one of the two certificates is not valid"),
        (url, "no_such_file.pem", "tls_failed", "cannot read"),
        (url, "no_certificate.pem", "tls_failed", "cannot use"),
        (f"https://localhost:{start_server('expired.pem')}", root, "tls_failed", "expired"),
        (f"https://localhost:{start_server('server.pem', maximum_version=ssl.TLSVersion.TLSv1_2)}", root, "tls_failed", "TLS"),
        (f"https://127.0.0.1:{port}", root, "no_endpoint", "IP address"),
        (f"http://localhost:{port}", root, "no_network", "failed"),
    ):
        status, found, message = identity(castor, folder, other_url, bundle)
        assert (status, found) == (1, reason) and words in message, (other_url, bundle, found, message)


if __name__ == "__main__":
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    with tempfile.TemporaryDirectory() as path:
        run(os.path.realpath(sys.argv[1]), pathlib.Path(path))
    print("castor checks the certificate of moto")
