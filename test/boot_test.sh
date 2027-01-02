#!/bin/bash
# Builds ISO images and disk images for amd64 and arm64 with castor, and starts them in virtual machines of both
# architectures. With Secure Boot, the firmware must start what castor signed, and refuse all the rest. A disk without a
# signature starts with Secure Boot off. It needs Linux, and the packages that .github/workflows/ci.yml installs. castor
# compiles a kernel for each architecture, which takes a long time when its cache does not have them.
# Usage: boot_test.sh <castor> <folder that boot_files.sh filled>
set -euo pipefail

castor=$(realpath "$1")
files=$(realpath "$2")
folder=$(mktemp -d)
trap 'kill $(jobs -p) 2> /dev/null || true; rm -rf "$folder"' EXIT
cd "$folder"

fail() {
  printf '%s\n' "$1" >&2
  for log in *.log; do printf '%s\n' "== $log"; tr -d '\r' < "$log" | tail -n 60; done >&2
  exit 1
}

openssl req -x509 -newkey rsa:2048 -nodes -subj '/CN=castor boot test' -keyout key.pem -out certificate.pem 2> openssl.log || fail 'openssl failed'
mkdir app
cp "$files"/{vmlinuz,busybox}-{amd64,arm64} "$files/Image-arm64" certificate.pem app/
chmod +x app/busybox-*
cat > app/greet.sh <<'SH'
echo "started: $1, process $$, $(busybox uname -m)"
echo "command line: $(busybox cat /proc/cmdline)"
[ -d /sys/firmware/efi ] && [ -c /dev/null ] && echo 'file systems: right'
echo "address: $(busybox ip -4 -o address show dev eth0 2> /dev/null | busybox awk '{ print $4 }')"
busybox poweroff -f
SH
cat > app/image.star <<'STAR'
def system(architecture: str) -> OciImage:
    return oci_image(
        name         = "system-" + architecture,
        files        = {"/bin/busybox": "busybox-" + architecture, "/greet.sh": "greet.sh"},
        architecture = architecture,
        entrypoint   = ["/bin/busybox", "sh", "/greet.sh", "a b"],
    )

systems = [system("amd64"), system("arm64")]

iso_image(
    name        = "system",
    images      = systems,
    kernels     = {"amd64": "vmlinuz-amd64", "arm64": "vmlinuz-arm64"},
    cmdline     = "console=ttyS0 console=ttyAMA0 panic=1",
    certificate = "certificate.pem",
)
iso_image(
    name        = "compiled",
    images      = systems,
    kernels     = {"amd64": linux_kernel(), "arm64": linux_kernel()},
    cmdline     = "console=ttyS0 console=ttyAMA0 panic=1 ip=dhcp",
    certificate = "certificate.pem",
)
def installer(name: str, install_on: str) -> IsoImage:
    return iso_image(
        name        = name,
        images      = systems,
        kernels     = {"amd64": "vmlinuz-amd64", "arm64": "vmlinuz-arm64"},
        cmdline     = "console=ttyS0 console=ttyAMA0 panic=1",
        certificate = "certificate.pem",
        install_on  = install_on,
    )

installer("smallest", "smallest_disk")
# The first disk of each test. The firmware of both architectures writes the same path.
installer("slot", "PciRoot(0x0)/Pci(0x10,0x0)")
installer("other_slot", "PciRoot(0x0)/Pci(0x1,0x0)")
installer("all_slots", "PciRoot(0x0)")
# This kernel for arm64 is not compressed. Without a command line, Linux has no console here.
iso_image(
    name        = "plain",
    images      = systems,
    kernels     = {"amd64": "vmlinuz-amd64", "arm64": "Image-arm64"},
    certificate = "certificate.pem",
)

def disk(
    name: str,
    image: OciImage,
    architecture: str,
    kernel: str | LinuxKernel,
    certificate: str | None = None,
) -> DiskImage:
    return disk_image(
        name        = "%s-%s" % (name, architecture),
        image       = image,
        kernel      = kernel,
        cmdline     = "console=ttyS0 console=ttyAMA0 panic=1",
        certificate = certificate,
    )

def disks(image: OciImage, architecture: str) -> None:
    disk("unsigned", image, architecture, "vmlinuz-" + architecture)
    disk("signed", image, architecture, "vmlinuz-" + architecture, "certificate.pem")
    disk("compiled", image, architecture, linux_kernel(), "certificate.pem")

[disks(image, architecture) for image, architecture in zip(systems, ["amd64", "arm64"])]
STAR
"$castor" build --secure-boot-key key.pem app/image.star out
iso=$folder/out/system.iso
# The same length, in the command line of each system. Its files are compressed.
LC_ALL=C sed 's/ttyAMA0 panic=1/ttyAMA0 panic=2/' "$iso" > damaged.iso
! cmp -s "$iso" damaged.iso || fail 'the ISO image has no command line to change'

# The owner of the keys, any GUID.
owner=77fa9abd-0359-4d32-bd60-28f4e78f784b

# start <name> <keys of the firmware> <medium: cd, usb or none> <text that ends the test> <disk>...
# Writes what the computer prints into <name>.log, and how QEMU ends into <name>.status. The variable `iso` is the ISO image, and
# `network` is the network card, if any. A disk with 4096 in its name has blocks of 4096 bytes. The first disk
# is the PCI device 0x10, the second one 0x11, and so on. QEMU reads `addr` as a hexadecimal number.
start() {
  local name=$1 keys=$2 medium=$3 last=$4 disk options index=0 devices=(${network:+-nic "user,model=$network"}) machine_id status=0
  shift 4
  cp "$keys" "$name.fd"
  : > "$name.log"
  case $medium in
    cd) devices+=(-device virtio-scsi-pci -device scsi-cd,drive=medium,bootindex=0) ;;
    usb) devices+=(-device qemu-xhci -device usb-storage,drive=medium,bootindex=0) ;;
  esac
  [[ $medium == none ]] || devices+=(-drive "if=none,id=medium,file=$iso,format=raw,readonly=on")
  for disk in "$@"; do
    index=$((index + 1))
    options=
    [[ $disk != *4096* ]] || options=,logical_block_size=4096,physical_block_size=4096
    # The firmware starts from the first disk. It can leave out the others until a program asks for them.
    [[ $index != 1 ]] || options+=,bootindex=1
    devices+=(-drive "if=none,id=disk$index,file=$disk,format=raw,cache=unsafe" -device "nvme,addr=1$((index - 1)),serial=$index,drive=disk$index$options")
  done
  timeout 300 "${machine[@]}" -m 512 -smp 2 -nodefaults -display none -serial stdio "${devices[@]}" \
    -drive "if=pflash,format=raw,unit=0,readonly=on,file=$code" -drive "if=pflash,format=raw,unit=1,file=$name.fd" \
    > "$name.log" 2>&1 < /dev/null &
  machine_id=$!
  # The computer turns itself off after the greeting. After a refusal, the firmware waits for a person.
  while kill -0 $machine_id 2> /dev/null; do
    if grep -aqE "$last" "$name.log"; then sleep 1; kill $machine_id 2> /dev/null || true; break; fi
    sleep 0.5
  done
  wait $machine_id || status=$?
  echo "$status" > "$name.status"
}

# expect <name> <text>...
expect() {
  local name=$1 text
  shift
  for text in "$@"; do grep -aqF "$text" "$name.log" || fail "$name.log needs: $text"; done
}

# expect_same <disk>: castor must not write to it.
expect_same() {
  cmp "$1" "$1.before" || fail "castor changed $1"
}

# test_architecture <amd64|arm64>
test_architecture() {
  local architecture=$1 machine code variables name disk block greeting
  mkdir "$architecture"
  case $architecture in
    amd64)
      machine=(qemu-system-x86_64 -machine q35,smm=on -accel tcg -global driver=cfi.pflash01,property=secure,value=on -cpu max)
      code=/usr/share/OVMF/OVMF_CODE_4M.secboot.fd
      variables=/usr/share/OVMF/OVMF_VARS_4M.fd
      name=x86_64
      ;;
    arm64)
      # QEMU 10.2 shows nothing of this firmware with `-cpu max`.
      # The firmware writes its variables to the flash, and then waits for a timer. With a thread for each processor, QEMU can
      # miss the start of that timer, and the firmware waits forever: https://gitlab.com/qemu-project/qemu/-/work_items/4914.
      # With one thread for the two processors, QEMU also has a timer that runs every 100 ms while a processor is busy, so it
      # almost always wakes in time.
      machine=(qemu-system-aarch64 -machine virt -accel 'tcg,thread=single' -cpu cortex-a76)
      code=/usr/share/AAVMF/AAVMF_CODE.secboot.fd
      variables=/usr/share/AAVMF/AAVMF_VARS.fd
      name=aarch64
      ;;
  esac
  pushd "$architecture" > /dev/null
  virt-fw-vars -i "$variables" -o own_keys.fd --set-pk $owner "$folder/certificate.pem" --add-kek $owner "$folder/certificate.pem" --add-db $owner "$folder/certificate.pem" --sb > keys.log 2>&1 || fail 'cannot write the keys of the firmware'
  greeting=("started: a b, process 1, $name" 'command line: console=ttyS0 console=ttyAMA0 panic=1' 'file systems: right')
  truncate -s 128M empty.img second.img foreign.img middle.img damaged.img plain.img compiled.img data.img
  truncate -s 400M empty4096.img
  truncate -s 16M small.img
  mkfs.ext4 -q data.img
  # The system would go over this text. Both ends of the disk are empty.
  echo 'my data' | dd of=middle.img bs=1M seek=9 conv=notrunc status=none
  for disk in second foreign data small; do cp --sparse=always $disk.img $disk.img.before; done

  local refused='the firmware goes on|castor: installed'
  start install own_keys.fd cd 'address:|the firmware goes on' empty.img &
  start install4096 own_keys.fd usb 'file systems:|the firmware goes on' empty4096.img &
  network=virtio-net-pci iso=$folder/out/compiled.iso start compiled own_keys.fd cd 'address:|the firmware goes on|Kernel panic' compiled.img &
  iso=$folder/out/plain.iso start plain own_keys.fd cd 'the firmware goes on' plain.img &
  start data own_keys.fd usb "$refused" data.img &
  start middle own_keys.fd cd "$refused" middle.img &
  start small own_keys.fd cd "$refused" small.img &
  iso=$folder/damaged.iso start damaged own_keys.fd cd "$refused" damaged.img &
  start two_disks own_keys.fd cd "$refused" second.img data.img.before &
  start foreign_keys "${variables%.fd}.ms.fd" cd 'castor: |Access Denied|Security Violation|No bootable' foreign.img &
  wait

  # The ISO image stays attached, so after the installation the computer starts from it again.
  for disk in install install4096; do
    expect $disk 'castor: installed. The computer starts again' 'castor: the disk has this system already, so castor starts it' "${greeting[@]}"
  done
  # QEMU gives this address with DHCP. The kernel of castor asks for it before the program starts.
  expect compiled 'castor: installed. The computer starts again' 'castor: the disk has this system already, so castor starts it' \
    "started: a b, process 1, $name" 'file systems: right' 'address: 10.0.2.15/24'
  expect plain 'castor: installed. The computer starts again' 'castor: starting Linux'
  [[ $(< plain.status) == 0 ]] || fail 'the system without a command line did not turn the computer off'
  expect data 'castor: this disk has data' 'castor: nothing changed on the disk'
  expect_same data.img
  expect middle 'castor: this disk has data' 'castor wrote only where the disk had zeros'
  [[ $(dd if=middle.img bs=1M skip=9 count=1 status=none | head -n 1 | tr -d '\0') == 'my data' ]] || fail 'castor changed the data in the middle of a disk'
  expect small 'castor: this disk is too small' 'castor: nothing changed on the disk'
  expect_same small.img
  expect damaged 'castor: the ISO image has wrong bytes'
  [[ $({ head -c 1M damaged.img; tail -c 1M damaged.img; } | tr -d '\0' | wc -c) == 0 ]] || fail 'castor made a disk with wrong bytes a system'
  expect two_disks 'castor: found 2 disks. Without install_on, castor needs exactly one' 'castor: nothing changed'
  expect_same second.img
  ! grep -aq 'castor: ' foreign_keys.log || fail 'the firmware started a program that its keys do not sign'
  grep -aqE 'Access Denied|Security Violation' foreign_keys.log || fail 'the firmware did not refuse the ISO image'
  expect_same foreign.img

  # An installation that lost power before its last writes, and a system with other bytes. The firmware can repair a disk
  # that has one of the two headers of the partition table, so this disk has none.
  cp --sparse=always empty.img stopped.img
  for block in 1 $((128 * 2048 - 1)); do dd if=/dev/zero of=stopped.img bs=512 seek=$block count=1 conv=notrunc status=none; done
  cp --sparse=always empty.img changed.img
  printf 'X' | dd of=changed.img bs=1 seek="$(LC_ALL=C grep -abo 'ttyAMA0 panic=1' changed.img | head -n 1 | cut -d : -f 1)" conv=notrunc status=none
  for disk in unsigned signed; do
    cp --sparse=always "$folder/out/$disk-$architecture.img" $disk.img
    cp --sparse=always $disk.img $disk.img.before
  done
  cp --sparse=always "$folder/out/compiled-$architecture.img" compiled_disk.img
  cp --sparse=always unsigned.img unsigned_refused.img
  cp --sparse=always signed.img signed_refused.img
  # Without keys, the firmware has Secure Boot off.
  start unsigned "$variables" none 'file systems:' unsigned.img &
  start signed own_keys.fd none 'file systems:' signed.img &
  start compiled_disk own_keys.fd none 'file systems:|Kernel panic' compiled_disk.img &
  start unsigned_refused own_keys.fd none 'file systems:|Access Denied|Security Violation|No bootable' unsigned_refused.img &
  start signed_refused "${variables%.fd}.ms.fd" none 'file systems:|Access Denied|Security Violation|No bootable' signed_refused.img &
  start disk own_keys.fd none 'file systems:' empty.img &
  start stopped own_keys.fd cd 'address:|the firmware goes on' stopped.img &
  start changed own_keys.fd cd 'file systems:|the firmware goes on' changed.img &
  wait
  expect disk "${greeting[@]}"
  expect compiled_disk "${greeting[@]}"
  expect stopped 'castor: installed. The computer starts again' "${greeting[@]}"
  expect changed 'castor: the disk has the ID of this system, but other bytes' 'castor does not start it'
  for disk in unsigned signed; do
    expect $disk "${greeting[@]}"
    grep -aqE 'Access Denied|Security Violation' ${disk}_refused.log || fail "the firmware did not refuse ${disk}_refused.img"
    ! grep -aqE 'castor: |file systems:' ${disk}_refused.log || fail "the firmware started ${disk}_refused.img"
    # The system uses only its memory, so the disk stays the same.
    expect_same $disk.img
  done

  # Each ISO image names the disk that gets the system. castor must not write to the others.
  for disk in large{1,2,3,4,5,6}; do truncate -s 256M $disk.img; done
  truncate -s 128M equal1.img equal2.img other1.img other2.img other3.img
  cp --sparse=always data.img least.img
  cp --sparse=always empty.img installed.img
  for disk in large{1,2,4,5,6} equal2 other1 other2 other3 least; do cp --sparse=always $disk.img $disk.img.before; done
  iso=$folder/out/smallest.iso start smallest own_keys.fd cd 'address:|the firmware goes on' large1.img equal1.img equal2.img &
  iso=$folder/out/smallest.iso start smallest_data own_keys.fd cd "$refused" large2.img least.img &
  iso=$folder/out/slot.iso start slot own_keys.fd cd 'address:|the firmware goes on' large3.img other1.img &
  iso=$folder/out/other_slot.iso start other_slot own_keys.fd cd "$refused" large4.img other2.img &
  iso=$folder/out/all_slots.iso start all_slots own_keys.fd cd "$refused" large5.img other3.img &
  # Another disk than the one of `install_on` has this system already.
  iso=$folder/out/slot.iso start installed own_keys.fd cd 'address:|the firmware goes on' large6.img installed.img &
  wait
  expect smallest 'castor: found 3 disks. castor installs on the smallest one' 'castor: disk of 128 MiB:' 'castor: PciRoot(0x0)/Pci(0x11,0x0)/' \
    'castor: installed. The computer starts again' 'castor: the disk has this system already, so castor starts it' "${greeting[@]}"
  expect smallest_data 'castor: disk of 128 MiB:' 'castor: PciRoot(0x0)/Pci(0x11,0x0)/' 'castor: this disk has data' 'castor: nothing changed on the disk'
  expect slot 'castor: disk of 256 MiB:' 'castor: PciRoot(0x0)/Pci(0x10,0x0)/' \
    'castor: installed. The computer starts again' 'castor: the disk has this system already, so castor starts it' "${greeting[@]}"
  expect other_slot 'castor: no disk is in the slot that install_on names:' 'castor: PciRoot(0x0)/Pci(0x1,0x0)' \
    'castor: PciRoot(0x0)/Pci(0x10,0x0)/' 'castor: PciRoot(0x0)/Pci(0x11,0x0)/' 'castor: nothing changed'
  expect all_slots 'castor: 2 disks are in this slot. Add the next part of the path to install_on:' 'castor: nothing changed'
  expect installed 'castor: the disk has this system already, so castor starts it' "${greeting[@]}"
  for disk in large{1,2,4,5,6} equal2 other1 other2 other3 least; do expect_same $disk.img; done
  popd > /dev/null
  echo "The ISO image installs and starts on $architecture, and the disk images start"
}

for architecture in amd64 arm64; do test_architecture $architecture; done
