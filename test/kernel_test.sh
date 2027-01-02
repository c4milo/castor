#!/bin/bash
# Compiles the kernel of `linux_kernel()` with castor, and compares its digest with that in kernel_digests.txt. With the suffix
# -btf, the kernel also has BTF. The test needs Docker or Podman, and a long time when the cache does not have the kernel. When
# a change of src/linux_kernel/ gives other digests, write the new ones into kernel_digests.txt after two computers gave the same.
# Usage: kernel_test.sh <castor> <amd64|arm64|amd64-btf> [option of castor build]...
set -euo pipefail

castor=$(realpath "$1")
kernel_name=$2
architecture=${kernel_name%-btf}
shift 2
repository=$(cd "$(dirname "$0")/.." && pwd)
folder=$(mktemp -d)
trap 'rm -rf "$folder"' EXIT
cd "$folder"

case $kernel_name in
  # Linux accepts CONFIG_DEBUG_INFO_BTF only when the container has pahole.
  *-btf) options='config = {"CONFIG_DEBUG_KERNEL": "y", "CONFIG_DEBUG_INFO_DWARF5": "y", "CONFIG_DEBUG_INFO_BTF": "y"}' ;;
  *) options= ;;
esac
# The program does not start here, so the header of a program for Linux is enough. It has the number of the architecture.
case $architecture in
  amd64) machine='\076' ;;
  arm64) machine='\267' ;;
esac
{ printf '\177ELF\2\1\1\0\0\0\0\0\0\0\0\0\2\0'"$machine"'\0\1\0\0\0'; head -c 40 /dev/zero; } > server
chmod +x server
cp "$repository/src/boot/test_certificate.pem" certificate.pem
cat > kernel.star <<STAR
system = oci_image(name = "system", files = {"/server": "server"}, architecture = "$architecture", entrypoint = ["/server"])
iso_image(name = "system", images = [system], kernels = {"$architecture": linux_kernel($options)}, certificate = "certificate.pem")
STAR
# CI gives a cache folder that has this kernel or nothing.
export XDG_CACHE_HOME=${KERNEL_CACHE:-$folder/cache}
"$castor" build "$@" --secure-boot-key "$repository/src/boot/test_key.pem" kernel.star out
kernel=$(find "$XDG_CACHE_HOME/castor/kernels" -maxdepth 1 -type f)
[[ -f $kernel ]] || { echo "the cache has more than one kernel: $kernel" >&2; exit 1; }
digest=$(openssl dgst -sha256 -r "$kernel" | cut -d ' ' -f 1)
echo "$digest  $kernel_name"
grep -qxF "$digest  $kernel_name" "$repository/test/kernel_digests.txt" || { echo "test/kernel_digests.txt has another digest for $kernel_name" >&2; exit 1; }
