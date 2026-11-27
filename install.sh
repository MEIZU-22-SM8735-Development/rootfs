#!/bin/sh
#
# install.sh -- create the ext4 root filesystem on the partition named "linux"
# and unpack the Arch Linux ARM cpio into it.
#
# Run this on the phone, from the initramfs rescue shell: boot the rescue image
# (its command line carries m2582.rootfs=none, see README.md step 2). That shell
# already has the USB gadget network up at 192.168.42.1/24 and a real mke2fs,
# so the only thing the host has to provide over HTTP is this script, mke2fs.conf
# and the rootfs cpio:
#
#   wget -q http://192.168.42.2:8000/install.sh -O /tmp/install.sh
#   sh /tmp/install.sh --dry-run      # print the plan, touch nothing
#   sh /tmp/install.sh                # format and unpack
#
# The target is never a hard-coded /dev/sdaN. The script looks for the GPT
# partition whose PARTNAME is "linux" and refuses everything else. On the dual
# layout /dev/sda24 is PARTNAME=linux (the Arch root) and /dev/sda25 is
# PARTNAME=userdata (the old Android data, retired on purpose). On a stock phone
# no partition is named linux at all: run repartition.sh --adopt-userdata first
# (it renames sda24 from userdata to linux), then this script. Formatting
# "userdata" is how the Arch root used to be destroyed by accident, so the name
# check is mandatory, not a warning.
#
# Usage:
#   sh install.sh [--dry-run] [--dev /dev/sdaN] [--size all|SIZE] [--label NAME]
#   sh install.sh --help
#
# Prerequisite for a phone that never ran Linux: the partition table has to be
# prepared once with repartition.sh (see README.md step 5.3).
#
# Environment:
#   BASE_URL   HTTP root that serves mke2fs.conf and the archive
#              (default http://192.168.42.2:8000)
#   ARCHIVE    archive file name under BASE_URL
#              (default ArchLinuxARM-aarch64-latest.cpio.gz)
#   DEV        target block device (still must be PARTNAME=linux)
#   SIZE       size argument for mke2fs; "all" (default) formats the whole
#              partition. Lazy inode-table init keeps that a few seconds.
#   LABEL      filesystem label (default archlinux)
#   MNT        temporary mount point (default /mnt/diskroot)
#   SYS_BLOCK  sysfs block directory, a test hook (default /sys/block)
#
# The rescue shell only has the busybox applets that /init created symlinks for;
# wc, df, ping and friends have to be called as "busybox <applet>".
set -eu

BASE_URL=${BASE_URL:-http://192.168.42.2:8000}
ARCHIVE=${ARCHIVE:-ArchLinuxARM-aarch64-latest.cpio.gz}
DEV=${DEV:-}
SIZE=${SIZE:-all}
LABEL=${LABEL:-archlinux}
MNT=${MNT:-/mnt/diskroot}
SYS_BLOCK=${SYS_BLOCK:-/sys/block}
DRY_RUN=${DRY_RUN:-0}

step() { printf '\n======== %s ========\n' "$*"; }
say() { printf '  %s\n' "$*"; }
die() { printf 'install: FAILED: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
Usage: sh install.sh [--dry-run] [--dev /dev/sdaN] [--size all|SIZE] [--label NAME]

  (no option)   format the partition named "linux" and unpack the cpio into it
  --dry-run     resolve and check the target, print every command, change nothing
  --dev PATH    target block device; its PARTNAME must still be "linux"
  --size SIZE   mke2fs size argument (default all = the whole partition)
  --label NAME  filesystem label (default archlinux)
  --help        this text

A stock phone has no partition named "linux": run repartition.sh
--adopt-userdata first. Only a partition whose PARTNAME is exactly "linux" is
formatted.

Environment: BASE_URL, ARCHIVE, DEV, SIZE, LABEL, MNT
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--dry-run) DRY_RUN=1 ;;
	--dev) [ $# -ge 2 ] || die '--dev needs an argument'; DEV=$2; shift ;;
	--size) [ $# -ge 2 ] || die '--size needs an argument'; SIZE=$2; shift ;;
	--label) [ $# -ge 2 ] || die '--label needs an argument'; LABEL=$2; shift ;;
	-h|--help) usage; exit 0 ;;
	*) usage >&2; die "unknown argument: $1" ;;
	esac
	shift
done

# ---------------------------------------------------------------------------
# GPT helpers. PARTNAME lives in the partition's sysfs uevent, which is also
# what the initramfs /init reads to find the root filesystem.
partname_of() { # partname_of <device path>
	name=${1##*/}
	for ev in "$SYS_BLOCK/$name/uevent" "$SYS_BLOCK"/*/"$name"/uevent; do
		[ -f "$ev" ] || continue
		sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1
		return 0
	done
	return 0
}

# find_by_partname <PARTNAME>; sets FOUND_DEV and FOUND_N.
find_by_partname() {
	wanted=$1
	FOUND_DEV=
	FOUND_N=0
	for ev in "$SYS_BLOCK"/*/*/uevent; do
		[ -f "$ev" ] || continue
		pn=$(sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1)
		[ "$pn" = "$wanted" ] || continue
		dn=$(sed -n 's/^DEVNAME=//p' "$ev" 2>/dev/null | head -1)
		[ -n "$dn" ] || continue
		FOUND_DEV=/dev/$dn
		FOUND_N=$((FOUND_N + 1))
	done
}

sectors_of() { # sectors_of <device path>, 512-byte sectors
	name=${1##*/}
	for p in "$SYS_BLOCK/$name/size" "$SYS_BLOCK"/*/"$name"/size; do
		if [ -f "$p" ]; then
			cat "$p"
			return 0
		fi
	done
	awk -v n="$name" '$4 == n { print $3 }' /proc/partitions
}

is_mounted() { # is_mounted <device path>
	grep -q "^$1 " /proc/mounts 2>/dev/null
}

# Print every partition name the kernel knows; this is what makes a stock phone
# obvious before anything is formatted.
dump_layout() {
	for ev in "$SYS_BLOCK"/*/*/uevent; do
		[ -f "$ev" ] || continue
		pn=$(sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1)
		dn=$(sed -n 's/^DEVNAME=//p' "$ev" 2>/dev/null | head -1)
		[ -n "$dn" ] || continue
		printf '  /dev/%-8s PARTNAME=%s\n' "$dn" "${pn:-<none>}"
	done
}

# ---------------------------------------------------------------------------
step '0/8 resolve and check the target partition'
say 'partitions the kernel knows:'
dump_layout
if [ -n "$DEV" ]; then
	if [ "$DRY_RUN" = 0 ] && [ ! -b "$DEV" ]; then
		die "$DEV is not a block device"
	fi
	name=$(partname_of "$DEV")
	if [ "$name" != linux ]; then
		die "$DEV has PARTNAME='${name:-<none>}', not 'linux' -- refusing to format it (a stock phone needs repartition.sh --adopt-userdata)"
	fi
	find_by_partname linux
	[ "$FOUND_N" -le 1 ] || die 'more than one partition is named linux; pass --dev explicitly'
else
	find_by_partname linux
	case $FOUND_N in
	0) die 'no partition is named linux -- on a stock phone run repartition.sh --adopt-userdata first (README.md step 5.3)' ;;
	1) DEV=$FOUND_DEV ;;
	*) die "$FOUND_N partitions are named linux; pass --dev explicitly" ;;
	esac
	if [ "$DRY_RUN" = 0 ] && [ ! -b "$DEV" ]; then
		die "$DEV is not a block device"
	fi
fi
sectors=$(sectors_of "$DEV")
case ${sectors:-x} in ''|*[!0-9]*) die "cannot read the size of $DEV" ;; esac
mib=$((sectors / 2 / 1024))
is_mounted "$DEV" && die "$DEV is mounted; unmount it first"
if [ "$SIZE" = all ]; then
	say "$DEV  PARTNAME=linux  $sectors sectors = $mib MiB -> ext4 over the whole partition"
	sizeclause=
else
	say "$DEV  PARTNAME=linux  $sectors sectors = $mib MiB -> ext4 $SIZE"
	sizeclause=" $SIZE"
fi
say "label '$LABEL', mount point $MNT"
say 'every byte currently on this partition will be overwritten'

if [ "$DRY_RUN" = 1 ]; then
	step '0/8 dry run: nothing was changed'
	cat <<EOF
Would run:
  wget -q -T 10 $BASE_URL/mke2fs.conf -O /tmp/mke2fs.conf
  mkdir -p $MNT
  MKE2FS_CONFIG=/tmp/mke2fs.conf /sbin/mke2fs -F -t ext4 -L $LABEL -m 1 \\
      -i 65536 -E lazy_itable_init=1 $DEV$sizeclause
  mount -t ext4 -o noatime $DEV $MNT
  cd $MNT && wget -q -O - $BASE_URL/$ARCHIVE | gzip -dc | cpio -i -d -m -u
  chroot $MNT /usr/bin/bash /root/arch-bringup/setup.sh
  umount $MNT
EOF
	say "dry run: $DEV was NOT formatted"
	exit 0
fi

step '1/8 fetch mke2fs.conf (this also proves the network works)'
# The mke2fs in the initramfs has no configuration file of its own; without one
# its ext4 feature list is empty. Using wget here doubles as the connectivity
# check: a failure at this point is a host HTTP server or usb0 problem.
wget -q -T 10 "$BASE_URL/mke2fs.conf" -O /tmp/mke2fs.conf ||
	die "cannot fetch $BASE_URL/mke2fs.conf -- is the host HTTP server running?"
say "mke2fs.conf: $(busybox wc -c </tmp/mke2fs.conf) bytes"

step "2/8 format $DEV ($SIZE, ext4)"
mkdir -p "$MNT"
if [ "$SIZE" = all ]; then
	set -- "$DEV"
else
	set -- "$DEV" "$SIZE"
fi
# -E lazy_itable_init=1 writes only the group descriptors and bitmaps now and
# lets the kernel zero the inode tables in the background. Without it a whole-
# partition mke2fs on this board ran for 40 minutes; with it, 7495 groups took
# 3 seconds. -m 1 keeps 1% for root, -i 65536 relaxes the inode ratio so a
# non-system partition does not need a 15 GB inode table.
#
# Never pipe mke2fs: the pipeline would report tail's exit status and the script
# would carry on with a half-formatted filesystem.
if ! MKE2FS_CONFIG=/tmp/mke2fs.conf /sbin/mke2fs -F -t ext4 -L "$LABEL" -m 1 \
	-i 65536 -E lazy_itable_init=1 "$@" >/tmp/mkfs.log 2>&1; then
	tail -20 /tmp/mkfs.log
	die 'mke2fs failed, see the log above'
fi
tail -6 /tmp/mkfs.log
say 'mke2fs returned 0'

step '3/8 mount (the kernel may zero inode tables in the background)'
mount -t ext4 -o noatime "$DEV" "$MNT" || die "cannot mount $DEV on $MNT"
busybox df -h "$MNT" | tail -1

step '4/8 stream the archive into the new filesystem'
cd "$MNT"
say "current content: $(ls -A "$MNT" | tr '\n' ' ')"
rc=0
wget -q -O - "$BASE_URL/$ARCHIVE" | gzip -dc | cpio -i -d -m -u 2>/tmp/cpio.err || rc=$?
tail -3 /tmp/cpio.err
[ "$rc" -eq 0 ] || die "unpacking failed (cpio rc=$rc)"
sync
say "after unpacking: $(busybox df -h "$MNT" | tail -1)"

step '5/8 verify the unpacked tree'
[ -x "$MNT/usr/lib/systemd/systemd" ] || die 'no systemd -- the unpack is incomplete'
[ -x "$MNT/usr/bin/bash" ] || die 'no bash -- the unpack is incomplete'
[ -d "$MNT/root/arch-bringup" ] || die 'no custom payload -- the archive was not built by prepare.sh'
say "os-release: $(. "$MNT/etc/os-release" 2>/dev/null && printf '%s' "$PRETTY_NAME")"
say "packages: $(ls "$MNT/var/lib/pacman/local" 2>/dev/null | grep -c .)"
say "top level entries: $(ls "$MNT" | grep -c .)"

step '6/8 one-time configuration inside the chroot'
# setup.sh only edits files, but bash needs /dev/null, and binding all three is
# cheaper than guessing; the device's /dev is devtmpfs.
for m in dev proc sys; do
	mkdir -p "$MNT/$m"
	mount -o bind "/$m" "$MNT/$m" 2>/dev/null || say "(bind /$m failed, setup.sh may still work)"
done
chroot "$MNT" /usr/bin/bash /root/arch-bringup/setup.sh || die 'setup.sh failed'
for m in dev proc sys; do umount "$MNT/$m" 2>/dev/null || true; done

step '7/8 clean up'
sync
umount "$MNT" || die "cannot unmount $MNT"
sync

step '8/8 done'
printf '\n'
say "Arch Linux ARM is installed on $DEV with label $LABEL."
say 'Next:'
say '  1) /usr/bin/m2582-reboot bootloader        # leave the rescue shell for fastboot'
say '  2) on the host: fastboot flash boot_a downloads/ARCH-NORMAL.img'
say '                  fastboot flash boot_b downloads/ARCH-NORMAL.img'
say '     (flash ARCH-RESCUE.img again to come back to this shell)'
say '  3) cold boot: power the phone off and on again; a warm reboot can leave'
say '     the panel dark on this board'
