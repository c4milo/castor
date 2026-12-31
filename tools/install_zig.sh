#!/usr/bin/env bash
#
# install_zig.sh: install the Zig release that castor builds with, checked against a pinned SHA-256,
# on a hosted runner of Linux, on x86-64 or arm64. It prints the directory to add to PATH.
#
# CI keeps the tarball in a cache. When the right tarball is already in the directory, the script does
# not download it. The script always checks its SHA-256.
#
# Usage: tools/install_zig.sh <install-dir>

set -euo pipefail

readonly version="0.16.0"
# SHA-256 of each tarball, from https://ziglang.org/download/index.json.
readonly sha256_x86_64_linux="70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00"
readonly sha256_aarch64_linux="ea4b09bfb22ec6f6c6ceac57ab63efb6b46e17ab08d21f69f3a48b38e1534f17"

if [[ $# -ne 1 ]]; then
  echo "usage: install_zig.sh <install-dir>" >&2
  exit 2
fi
readonly install_dir="$1"

case "$(uname -s) $(uname -m)" in
  "Linux x86_64") platform="x86_64-linux"; expected="$sha256_x86_64_linux" ;;
  "Linux aarch64" | "Linux arm64") platform="aarch64-linux"; expected="$sha256_aarch64_linux" ;;
  *) echo "install_zig.sh: no pinned Zig for $(uname -s) on $(uname -m)" >&2; exit 1 ;;
esac

name="zig-${platform}-${version}"
mkdir -p "$install_dir"
if ! echo "${expected}  ${install_dir}/${name}.tar.xz" | sha256sum --check &> /dev/null; then
  # ziglang.org sometimes stops in the middle of a transfer, and curl then waits forever. With these
  # limits, curl stops a transfer that is slower than 100 kB/s for 20 seconds, and tries again.
  curl --fail --silent --show-error --location --connect-timeout 20 \
    --speed-limit 100000 --speed-time 20 --retry 8 --retry-delay 2 --retry-all-errors \
    --output "${install_dir}/${name}.tar.xz" "https://ziglang.org/download/${version}/${name}.tar.xz"
fi
actual="$(sha256sum "${install_dir}/${name}.tar.xz" | cut -d' ' -f1)"
if [[ "$actual" != "$expected" ]]; then
  echo "install_zig.sh: ${name}.tar.xz has SHA-256 ${actual}, but ${expected} is pinned" >&2
  exit 1
fi
tar -xJf "${install_dir}/${name}.tar.xz" -C "$install_dir"

echo "${install_dir}/${name}"
