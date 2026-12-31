"""Checks what `cloud_config` writes with the program that reads it.

Usage: check_user_data.py [--all-arguments] <folder of cloud-init>

It runs `cloud-init schema` on each text. It also compares the values that PyYAML reads: with the declared ones for
test/cloud_init_values.star, and with those that a JSON parser reads for the other files. The schema alone is not
enough: it accepts an emoji that PyYAML reads as two broken characters. Run it in the folder of castor, after `zig build`,
with the packages of requirements.txt.
"""

import argparse
import json
import os
import pathlib
import subprocess
import sys
import tempfile

import yaml

CASTOR = "zig-out/bin/castor"
# The file with every argument that castor accepts. `zig build test` checks that castor still writes it.
ALL_ARGUMENTS = pathlib.Path("test/cloud_config_all.yaml")
MISTAKE = '#cloud-config\n{"runcmd":5}\n'
MISTAKE_MESSAGE = "runcmd: 5 is not of type 'array'"


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("cloud_init", type=pathlib.Path)
    parser.add_argument("--all-arguments", action="store_true", help="also check a file that only the newest version knows")
    options = parser.parse_args()

    # cloud-init accepts every file when it finds no jsonschema. So it must first refuse a file with a mistake.
    is_valid, output = run_schema(options.cloud_init, MISTAKE)
    if is_valid or MISTAKE_MESSAGE not in output:
        sys.exit(f"cloud-init did not find the mistake in {MISTAKE!r}:\n{output}")

    values = json.loads(pathlib.Path("test/cloud_init_values.json").read_text(encoding="utf-8"))
    check(options.cloud_init, "test/cloud_init_values.star", user_data_of("test/cloud_init_values.star", 1)[0], values)
    for text in user_data_of("examples/web_servers.star", 2):
        check(options.cloud_init, "examples/web_servers.star", text)
    if options.all_arguments:
        check(options.cloud_init, str(ALL_ARGUMENTS), ALL_ARGUMENTS.read_bytes().decode("utf-8"))


def user_data_of(path, count):
    """The user data of each instance in a file, in the order of the file."""
    result = subprocess.run([CASTOR, "show", "--json", path], stdout=subprocess.PIPE, check=True)
    resources = [json.loads(line) for line in result.stdout.decode("utf-8").splitlines()]
    texts = [each["arguments"]["user_data"] for each in resources if "user_data" in each.get("arguments", {})]
    if len(texts) != count:
        sys.exit(f"{path}: found {len(texts)} texts of user data, and expected {count}")
    return texts


def check(cloud_init, name, text, values=None):
    """Checks one text. Without `values`, the text must have the same values for a parser of JSON."""
    is_valid, output = run_schema(cloud_init, text)
    # Only a newer version prints the deprecated keys, and it accepts them.
    if not is_valid or "deprecat" in output.lower():
        sys.exit(f"{name}: cloud-init does not accept the user data:\n{output}\n{text}")
    if values is None:
        values = json.loads(text.removeprefix("#cloud-config\n"))
    difference = find_difference(values, yaml.safe_load(text), "")
    if difference:
        sys.exit(f"{name}: PyYAML reads another value {difference}\n{text}")
    print(f"{name}: {len(values)} arguments are right")


def run_schema(cloud_init, text):
    """Whether `cloud-init schema` accepts the text, and what it prints."""
    with tempfile.TemporaryDirectory() as folder:
        path = pathlib.Path(folder, "user-data")
        path.write_bytes(text.encode("utf-8"))
        result = subprocess.run(
            [sys.executable, "-m", "cloudinit.cmd.main", "schema", "--config-file", path],
            env={**os.environ, "PYTHONPATH": str(cloud_init.resolve())},
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
    return result.returncode == 0, result.stdout.decode("utf-8", "replace")


def find_difference(expected, found, path):
    """Where two values differ, or None. `==` is not enough, because 1, 1.0 and True are equal in Python."""
    if type(expected) is not type(found):
        return f"at {path}: {found!r}, and not {expected!r}"
    if isinstance(expected, dict) and expected.keys() == found.keys():
        pairs = [(expected[key], found[key], f"{path}.{key}") for key in expected]
    elif isinstance(expected, list) and len(expected) == len(found):
        pairs = [(*pair, f"{path}[{index}]") for index, pair in enumerate(zip(expected, found))]
    else:
        return None if expected == found else f"at {path}: {found!r}, and not {expected!r}"
    return next(filter(None, (find_difference(*pair) for pair in pairs)), None)


main()
