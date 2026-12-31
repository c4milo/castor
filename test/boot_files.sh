#!/bin/bash
# Gets the kernels and the programs for boot_test.sh from the packages of Ubuntu 26.04, for amd64 and for arm64. It needs
# root, because it adds the other architecture to apt.
# Usage: boot_files.sh <folder>
set -euo pipefail

mkdir -p "$1"
cd "$1"
for architecture in amd64 arm64; do dpkg --add-architecture "$architecture"; done
apt-get update --quiet
for architecture in amd64 arm64; do
  packages=$(mktemp -d)
  kernel=$(apt-cache depends "linux-image-virtual:$architecture" | awk '/Depends: linux-image-[0-9]/ { print $2 }')
  # apt leaves out the architecture of this computer.
  [[ $kernel == *:* ]] || kernel=$kernel:$architecture
  # apt downloads as another user, who cannot write here.
  (cd "$packages" && apt-get download --quiet -o APT::Sandbox::User=root "$kernel" "busybox-static:$architecture")
  for package in "$packages"/*.deb; do dpkg-deb --extract "$package" "$packages/files"; done
  cp "$packages/files/usr/bin/busybox" "busybox-$architecture"
  cp "$packages"/files/boot/vmlinuz-* "vmlinuz-$architecture"
  rm -r "$packages"
done
# Ubuntu's file for arm64 is an EFI program with the kernel in a section. That one is another EFI program, which decompresses
# the kernel. The test needs both the compressed kernel and the other one.
python3 -I - <<'PY'
import struct
from compression import zstd

with open("vmlinuz-arm64", "rb") as file:
    data = file.read()
coff = struct.unpack_from("<I", data, 0x3C)[0] + 4
sections = coff + 20 + struct.unpack_from("<H", data, coff + 16)[0]
for index in range(struct.unpack_from("<H", data, coff + 2)[0]):
    name, size, _, _, start = struct.unpack_from("<8sIIII", data, sections + 40 * index)
    if name.rstrip(b"\0") == b".linux":
        data = data[start : start + size]
with open("vmlinuz-arm64", "wb") as file:
    file.write(data)
# drivers/firmware/efi/libstub/zboot-header.S of Linux has the format.
magic, start, size = struct.unpack_from("<4sII", data, 4)
assert magic == b"zimg"
with open("Image-arm64", "wb") as file:
    file.write(zstd.decompress(data[start : start + size]))
PY
chmod 644 vmlinuz-* Image-arm64
