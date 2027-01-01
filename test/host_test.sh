#!/bin/bash
# Builds the servers of examples/container_host/ with castor, and starts them in virtual machines. Each server runs one
# container, which writes to the data disks. The test starts the server again and looks for what the container wrote. Then it
# takes a disk away, and it starts a server with a disk that has other data. It needs Linux, QEMU and a static busybox.
# Usage: host_test.sh <castor> <amd64|arm64> <root.tar> <root.tar without a runtime> <busybox>
# examples/container_host/Dockerfile makes both tar files. The second one needs --build-arg RUNTIME_PACKAGES=
set -euo pipefail

castor=$(realpath "$1")
architecture=$2
root=$(realpath "$3")
other_root=$(realpath "$4")
busybox=$(realpath "$5")
examples=$(cd "$(dirname "$0")/../examples" && pwd)
folder=$(mktemp -d)
trap 'kill $(jobs -p) 2> /dev/null || true; rm -rf "$folder"' EXIT
cd "$folder"

fail() {
  printf '%s\n' "$1" >&2
  for log in *.log; do printf '%s\n' "== $log"; tr -d '\r' < "$log" | tail -n 60; done >&2
  exit 1
}

cp -R "$examples/container_host" .
mkdir build
cp "$root" build/root.tar
cp "$other_root" build/other_root.tar
cp "$busybox" build/busybox
chmod +x build/busybox
# The agent of containerd. On a host with the other runtime, it runs the program itself.
cat > build/agent <<'SH'
#!/bin/bash
say() { echo "agent: $*" > /dev/console; }
# This returns when chrony has started.
systemctl start chrony
say "$(< /proc/sys/kernel/hostname): process 1 is $(< /proc/1/comm), chrony is $(systemctl is-active chrony)"
if mountpoint --quiet /srv; then
  mkdir -p /srv/data
  say "data: $(findmnt --noheadings --output FSTYPE /srv) on $(cat /sys/block/md*/md/level 2> /dev/null || echo 'one disk')"
  if [[ $0 == /usr/bin/agent ]]; then
    ctr image import --index-name writer /usr/share/writer.tar > /dev/console 2>&1
    ctr run --rm --mount type=bind,src=/srv/data,dst=/data,options=rbind:rw writer writer > /dev/console 2>&1
  else
    command -v containerd ctr runc > /dev/console && echo "the host has containerd" > /dev/console
    echo "other runtime: found $(wc -l < /srv/data/text || echo no) lines" > /dev/console
    echo line >> /srv/data/text
  fi
  failed=$(systemctl --failed --no-legend --plain) || failed=unknown
  say "failed units: ${failed:-none}"
else
  say "no data disks, containerd is $(systemctl is-active containerd)"
fi
systemctl poweroff
sleep infinity
SH
chmod +x build/agent
cat > writer.star <<STAR
oci_image(
    name         = "writer",
    files        = {"/bin/busybox": "build/busybox"},
    architecture = "$architecture",
    entrypoint   = ["/bin/busybox", "sh", "-c", "echo container: found \$(busybox wc -l < /data/text || echo no) lines; echo line >> /data/text"],
)
STAR
"$castor" build writer.star images
tar -C images/writer -cf build/writer.tar .
# Another runtime: one program and its service.
printf '[Unit]\nRequiresMountsFor=/srv\n\n[Service]\nExecStart=/usr/bin/runtime\n' > build/runtime.service
printf '[Unit]\nWants=runtime.service\n' > build/runtime.conf
cat > hosts.star <<STAR
load("container_host/containerd.star", "CONTAINERD")
load("container_host/host.star", "container_host")

OTHER = {
    "/etc/systemd/system/multi-user.target.d/runtime.conf": "build/runtime.conf",
    "/etc/systemd/system/runtime.service":                  "build/runtime.service",
    "/usr/bin/runtime":                                     "build/agent",
}

def host(name: str, raid_level: str, data_disks: int, runtime: dict[str, str] = CONTAINERD, rootfs: str = "build/root.tar") -> None:
    container_host(
        name,
        architecture = "$architecture",
        raid_level   = raid_level,
        data_disks   = data_disks,
        runtime      = runtime,
        rootfs       = rootfs,
        files        = {"/usr/share/writer.tar": "build/writer.tar"},
        cmdline      = "console=ttyS0 console=ttyAMA0 panic=1",
    )

host("raid0", "raid0", 3)
host("raid1", "raid1", 2)
host("one", "none", 1, OTHER, "build/other_root.tar")
STAR
"$castor" build hosts.star images

case $architecture in
  amd64)
    machine=(qemu-system-x86_64 -machine q35 -accel tcg -cpu max)
    code=/usr/share/OVMF/OVMF_CODE_4M.fd
    variables=/usr/share/OVMF/OVMF_VARS_4M.fd
    ;;
  arm64)
    # test/boot_test.sh says why one thread runs both processors.
    machine=(qemu-system-aarch64 -machine virt -accel 'tcg,thread=single' -cpu cortex-a76)
    code=/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd
    variables=/usr/share/AAVMF/AAVMF_VARS.fd
    ;;
esac

# start <name of the log> <host> <data disk>...: returns when the computer is off.
start() {
  local name=$1 host=$2 disk index=0 devices=()
  shift 2
  cp --sparse=always "images/$host.img" "$name.img"
  cp "$variables" "$name.fd"
  for disk in "$@"; do
    index=$((index + 1))
    devices+=(-drive "if=none,id=disk$index,file=$disk,format=raw,cache=unsafe" -device "nvme,serial=disk$index,drive=disk$index")
  done
  timeout 600 "${machine[@]}" -m 2560 -smp 2 -nodefaults -display none -serial stdio -no-reboot \
    -drive "if=pflash,format=raw,unit=0,readonly=on,file=$code" -drive "if=pflash,format=raw,unit=1,file=$name.fd" \
    -drive "if=none,id=system,file=$name.img,format=raw,cache=unsafe" -device virtio-blk-pci,drive=system,bootindex=0 \
    "${devices[@]}" -netdev user,id=network -device virtio-net-pci,netdev=network,romfile= > "$name.log" 2>&1 < /dev/null || echo "QEMU ended with $?" >> "$name.log"
  rm "$name.img"
}

# expect <name of the log> <text>...
expect() {
  local name=$1 text
  shift
  for text in "$@"; do grep -aqF "$text" "$name.log" || fail "$name.log needs: $text"; done
}

# used_disk <file>: a disk that had data, with zeros only in its first and its last MiB.
used_disk() {
  { head -c 1M /dev/zero; head -c 510M /dev/zero | tr '\0' x; head -c 1M /dev/zero; } > "$1"
}

test_raid0() {
  for disk in raid0_{1,2,3}; do used_disk "$disk"; done
  start raid0_first raid0 raid0_{1,2,3}
  start raid0_again raid0 raid0_{1,2,3}
  # Two of the three disks.
  for disk in raid0_{1,2}; do cp --sparse=always "$disk" "$disk.before"; done
  start raid0_missing raid0 raid0_{1,2}
}

test_raid1() {
  for disk in raid1_{1,2}; do used_disk "$disk"; done
  start raid1_first raid1 raid1_{1,2}
  start raid1_missing raid1 raid1_2
  # The first disk is back, without what the container wrote in between.
  start raid1_back raid1 raid1_{1,2}
  # Each read of the first disk fails.
  printf '[inject-error]\nevent = "none"\niotype = "read"\nerrno = "5"\nonce = "off"\n' > read_error.conf
  start raid1_unreadable raid1 "blkdebug:$PWD/read_error.conf:raid1_1" raid1_2
}

test_one() {
  truncate -s 512M one_1
  # The power failed while the host made the file system.
  mkfs.xfs -q -L preparing one_1
  start one_first one one_1
  start one_again one one_1
}

test_other_data() {
  truncate -s 512M other_{1,2,3}
  mkfs.ext4 -q other_2
  for disk in other_{1,2,3}; do cp --sparse=always "$disk" "$disk.before"; done
  start other raid0 other_{1,2,3}
}

test_raid0 &
test_raid1 &
test_one &
test_other_data &
wait

for name in raid0_first raid0_again raid1_first raid1_missing raid1_back raid1_unreadable one_first one_again; do
  expect $name "agent: ${name%%_*}: process 1 is systemd, chrony is active" 'agent: failed units: none'
done
expect raid0_first 'agent: data: xfs on raid0' 'container: found no lines'
expect raid0_again 'agent: data: xfs on raid0' 'container: found 1 lines'
expect raid1_first 'agent: data: xfs on raid1' 'container: found no lines'
expect raid1_missing 'agent: data: xfs on raid1' 'container: found 1 lines' 'prepare-disks: the array is degraded'
# Linux adds the disk again by itself, or leaves it outside the array. That depends on the disk that it finds first.
expect raid1_back 'agent: data: xfs on raid1' 'container: found 2 lines'
expect raid1_unreadable 'agent: data: xfs on raid1' 'container: found 3 lines' 'cannot read it' 'Disks outside the array: /dev/nvme'
# This host has the other runtime.
expect one_first 'agent: data: xfs on one disk' 'other runtime: found no lines'
expect one_again 'agent: data: xfs on one disk' 'other runtime: found 1 lines'
! grep -aqF 'the host has containerd' one_first.log || fail 'the host with the other runtime has containerd'
# The agent starts without the data disks too, and the host does not write to them.
expect raid0_missing 'prepare-disks: cannot start the array' 'agent: no data disks, containerd is inactive'
expect other 'prepare-disks: the host needs 3 blank disks, and 2 are blank' 'agent: no data disks, containerd is inactive'
expect other 'agent: raid0: process 1 is systemd, chrony is active'
for disk in raid0_{1,2} other_{1,2,3}; do cmp "$disk" "$disk.before" || fail "the host changed $disk"; done
echo "The container hosts start on $architecture, and keep their data"
