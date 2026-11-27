#!/bin/sh
#
# prepare.sh -- build the files the phone downloads in the rescue shell:
#
#   downloads/ArchLinuxARM-aarch64-latest.cpio.gz
#       the whole Arch Linux ARM root filesystem as a newc cpio.gz, with the
#       payload/ tree appended under /root/arch-bringup
#   downloads/install.sh, wipe-android.sh, mke2fs.conf, verify-arch.sh,
#   build-mesa.sh, m2582-kde
#       device-side helpers the rescue shell fetches with wget
#
# The archive is the only root filesystem artifact. It is streamed on the phone
# (wget | gzip -dc | cpio -i) into a freshly formatted ext4, so it never has to
# pass through fastboot -- see README.md, "Why not a disk image".
#
# Inputs:
#   downloads/ArchLinuxARM-aarch64-latest.tar.gz   from fetch-rootfs.sh
#   downloads/mesa-26.2.6.tar.xz                   from fetch-rootfs.sh
#   payload/, mesa/                                this repository
#   ../firmware/adsp-fw/                           sibling firmware repository
#                                                  (override with FIRMWARE_DIR)
#   ../initramfs/build-initramfs.py                sibling initramfs repository;
#                                                  its applet list and /init are
#                                                  cross-checked (INITRAMFS_DIR)
#
# Usage:
#   sh prepare.sh                  build the archive (~3 minutes, ~2.1 GB temp)
#   sh prepare.sh --skip-firmware  build it without the ADSP firmware
#   sh prepare.sh --help
#
# Environment: DOWNLOADS, FIRMWARE_DIR, MESA_VER, INITRAMFS_DIR
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DL=${DOWNLOADS:-$repo/downloads}
MESA_VER=${MESA_VER:-26.2.6}
FIRMWARE_DIR=${FIRMWARE_DIR:-$repo/../firmware/adsp-fw}
# The initramfs repository owns build-initramfs.py (and its applet list) and the
# /init that the rescue mode depends on.
INITRAMFS_DIR=${INITRAMFS_DIR:-$repo/../initramfs}

PAY=$repo/payload
STAGE=$DL/stage
TAR=$DL/ArchLinuxARM-aarch64-latest.tar.gz
CPIO=$DL/ArchLinuxARM-aarch64-latest.cpio.gz
MESA_TAR=$DL/mesa-$MESA_VER.tar.xz
MESA_PATCH=$repo/mesa/mesa-a825-$MESA_VER.patch
WITH_FIRMWARE=1

step() { printf '\n======== %s ========\n' "$*"; }
say() { printf '  %s\n' "$*"; }
die() { printf 'prepare: FAILED: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
Usage: sh prepare.sh [--skip-firmware]

  (no option)      append payload/, the Mesa source and the ADSP firmware,
                   then write downloads/ArchLinuxARM-aarch64-latest.cpio.gz
  --skip-firmware  leave the ADSP firmware out (no battery/charging on the phone)
  --help           this text

Environment: DOWNLOADS, FIRMWARE_DIR, MESA_VER, INITRAMFS_DIR
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--skip-firmware) WITH_FIRMWARE=0 ;;
	-h|--help) usage; exit 0 ;;
	*) usage >&2; die "unknown argument: $1" ;;
	esac
	shift
done

step '0/6 check the inputs'
[ -f "$TAR" ] || die "missing $TAR -- run sh fetch-rootfs.sh first"
[ -f "$MESA_TAR" ] || die "missing $MESA_TAR -- run sh fetch-rootfs.sh first"
[ -f "$MESA_PATCH" ] || die "missing $MESA_PATCH"
command -v fakeroot >/dev/null 2>&1 ||
	die 'fakeroot is required to record the root-owned files (Arch: pacman -S fakeroot)'
command -v cpio >/dev/null 2>&1 || die 'cpio is required (Arch: pacman -S cpio)'
say "rootfs archive: $TAR"
say "mesa source:    $MESA_TAR"

# The tar is unpacked (2.1 GB) next to the 955 MB cpio, so keep some headroom.
free_kb=$(df -Pk "$DL" | awk 'NR == 2 { print $4 }')
case ${free_kb:-x} in ''|*[!0-9]*) ;;
*) [ "$free_kb" -ge 6291456 ] ||
	die "only $((free_kb / 1024)) MiB free in $DL; the build needs about 6 GiB" ;;
esac

step '1/6 assemble the tree that goes to /root/arch-bringup'
rm -rf "$STAGE"
mkdir -p "$STAGE"
cp -a "$PAY"/. "$STAGE"/
cp -a "$MESA_PATCH" "$STAGE"/
cp -a "$MESA_TAR" "$STAGE"/
# The ADSP firmware is the backend of battery and charging: without it
# remoteproc0 stays offline, qcom-battmgr-bat reports nothing, and the PMIC's
# hardware protection cuts power under load (the phone "switches itself off").
# It lives in the root filesystem, not the initramfs: 20 MB would not fit the
# boot partition and it must not travel with the kernel.
if [ "$WITH_FIRMWARE" = 1 ]; then
	[ -d "$FIRMWARE_DIR" ] || die "missing $FIRMWARE_DIR -- clone the firmware repository next to this one, or pass FIRMWARE_DIR, or use --skip-firmware"
	count=$(ls "$FIRMWARE_DIR" | grep -c . || true)
	[ "$count" -gt 0 ] || die "$FIRMWARE_DIR is empty"
	mkdir -p "$STAGE/firmware/qcom/tuna"
	cp -a "$FIRMWARE_DIR"/. "$STAGE/firmware/qcom/tuna"/
	say "ADSP firmware: $count files from $FIRMWARE_DIR"
else
	say 'ADSP firmware skipped (--skip-firmware): no battery or charging support'
fi
# mke2fs.conf is for the rescue shell only; it must not appear in the root
# filesystem where the distro(e2fsprogs) already ships its own.
rm -f "$STAGE/mke2fs.conf"
chmod 755 "$STAGE/init-firstboot" "$STAGE/setup.sh" "$STAGE/build-mesa.sh" \
	"$STAGE/m2582-usb-net.sh" "$STAGE/m2582-kde" "$STAGE/verify-arch.sh" \
	"$STAGE/m2582-factory-address.py"
chmod 644 "$STAGE/fstab" "$STAGE"/*.service "$STAGE/pacman.conf" \
	"$STAGE"/*.patch "$STAGE"/*.conf
du -sh "$STAGE" | sed 's/^/    total /'

step '2/6 publish the device-side helpers into downloads/'
cp -a "$repo/install.sh" "$DL/install.sh"
cp -a "$repo/repartition.sh" "$DL/repartition.sh"
cp -a "$repo/wipe-android.sh" "$DL/wipe-android.sh"
cp -a "$PAY/mke2fs.conf" "$DL/mke2fs.conf"
cp -a "$STAGE/verify-arch.sh" "$DL/verify-arch.sh"
cp -a "$STAGE/build-mesa.sh" "$DL/build-mesa.sh"
cp -a "$STAGE/m2582-kde" "$DL/m2582-kde"
ls -l "$DL"/repartition.sh "$DL"/install.sh "$DL"/wipe-android.sh \
	"$DL"/mke2fs.conf | sed 's/^/   /'

step '3/6 tar.gz -> newc cpio.gz (payload appended at the end)'
# Do not convert with `bsdtar --format=newc @x.tar.gz`: libarchive's newc writer
# emits tar hard-link entries with the file-type bits cleared, and BusyBox cpio
# then aborts with "unrecognized file type" (49117 entries, 1833 broken).
# BusyBox cpio does not restore hard links either, so the archive has to be
# "one inode per path": unpack, break up every nlink>1 file, then pack with GNU
# cpio in the same fakeroot session (the owners are process state).
BUILD=$DL/build
rm -rf "$BUILD"
mkdir -p "$BUILD/root"
rm -f "$CPIO"

set -o pipefail 2>/dev/null || true
fakeroot sh "$repo/tools/mkrootfs-cpio.sh" "$DL" |
	python3 "$repo/tools/mkcpio.py" --extras "$STAGE" |
	gzip -1 >"$CPIO"
say "$CPIO  $(wc -c <"$CPIO") bytes"

step '4/6 spot-check the archive'
gzip -dc "$CPIO" | cpio -it 2>/dev/null | tail -12 | sed 's/^/   /'
printf '\n'
say "entries: $(gzip -dc "$CPIO" | cpio -it 2>/dev/null | wc -l)"
say "sha256:  $(sha256sum "$CPIO" | cut -d' ' -f1)"

step '5/6 cross-check the sibling initramfs repository (advisory)'
# The rescue shell is BusyBox with a hand-picked applet list: a command that is
# not linked there fails silently at install time. build-initramfs.py, which owns
# that list, and /init both live in the sibling initramfs repository.
if [ -f "$INITRAMFS_DIR/build-initramfs.py" ]; then
	applets=$(sed -n '/^APPLETS = (/,/^)/p' "$INITRAMFS_DIR/build-initramfs.py" |
		grep -o "'[a-z0-9_]*'" | tr -d "'" | tr '\n' ' ' || true)
	if [ -n "$applets" ]; then
		# sgdisk/gpt-tool/pacman are documented or static binaries, never applets.
		for cmd in wc df ping find du stat tar od md5sum wipefs; do
			bare=$(grep -lE "(^|[|;&(] *)$cmd( |\$)" "$repo/install.sh" \
				"$repo/wipe-android.sh" "$repo/repartition.sh" 2>/dev/null |
				tr '\n' ' ' || true)
			[ -n "$bare" ] || continue
			case " $applets " in
			*" $cmd "*) continue ;;
			esac
			# A guarded call (command -v <cmd>) has a fallback, so it is fine.
			if grep -q "command -v $cmd" "$repo/install.sh" "$repo/wipe-android.sh" \
				"$repo/repartition.sh"; then
				continue
			fi
			say "WARNING: $cmd is used in $bare but is not in the rescue applet list"
		done
		say 'applet cross-check done'
	else
		say "could not read the applet list from $INITRAMFS_DIR/build-initramfs.py"
	fi
else
	say "(no $INITRAMFS_DIR/build-initramfs.py; clone the initramfs repository as"
	say ' ../initramfs, or point INITRAMFS_DIR at it, to enable the applet check)'
fi
if [ -f "$INITRAMFS_DIR/initramfs/init" ]; then
	grep -q 'm2582.rootfs=none' "$INITRAMFS_DIR/initramfs/init" ||
		say 'WARNING: the initramfs /init does not mention m2582.rootfs=none; the rescue image would not work'
	grep -q '192.168.42.1' "$INITRAMFS_DIR/initramfs/init" ||
		say 'WARNING: the initramfs /init does not set up 192.168.42.1; install.sh assumes that address'
	say "initramfs source: $INITRAMFS_DIR (rescue trigger and usb0 address checked)"
else
	say "(no $INITRAMFS_DIR/initramfs/init; clone the initramfs repository as ../initramfs,"
	say ' or point INITRAMFS_DIR at it, to enable the rescue-mode check)'
fi

step '6/6 done'
printf '\n'
say 'Serve the directory over the gadget network, from the host:'
say "  python3 -m http.server 8000 --bind 0.0.0.0 --directory $DL"
say 'Then in the rescue shell: wget -q http://192.168.42.2:8000/install.sh -O /tmp/install.sh'
