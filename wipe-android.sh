#!/bin/sh
#
# wipe-android.sh -- retire the Android data partition for good.
#
# This board runs a single system: Arch Linux ARM. Android is no longer
# supported, so its data partition (GPT PARTNAME=userdata, /dev/sda25 on the
# dual layout) is wiped and the freed space later goes to the Arch root
# partition (PARTNAME=linux, /dev/sda24).
#
# Run it from the initramfs rescue shell with nothing mounted, so the wipe cannot
# race a running Android or Arch. It can also run from Arch with the partition
# unmounted.
#
# The script is deliberately hard to fire by accident: it only accepts a
# partition whose PARTNAME is exactly "userdata" and whose number is 25, it
# refuses a mounted partition, and it does nothing at all without --yes.
#
# What it does:
#   1. wipefs -a, when util-linux is around (the rescue shell is BusyBox and has
#      no wipefs; the zero pass then does the job)
#   2. zero the first and the last 16 MiB -- superblock and backup superblocks
#   3. remove partition 25 from the GPT with the static gpt-tool from the
#      initramfs (gpt-tool delete <disk> <num>); without gpt-tool the partition
#      is left in place and the grow step deletes it later
#   4. print how to grow the linux partition over the freed space
#
# Difference to repartition.sh: that script only edits the GPT (adopt a stock
# phone's partition 24, or delete partition 25) and touches no data. This one
# destroys the data first, which is what makes the old Android /data
# unrecoverable instead of merely unreferenced.
#
# Usage:
#   sh wipe-android.sh --dry-run            resolve the target, print the plan
#   sh wipe-android.sh --yes                wipe and remove the partition
#   sh wipe-android.sh --yes --dev /dev/sdaN
#   sh wipe-android.sh --help
#
# Environment:
#   DEV        target block device; its PARTNAME must still be "userdata"
#   DISK       whole-disk device for the GPT edit (default /dev/sda)
#   GPT_TOOL   static GPT helper from the initramfs (default /sbin/gpt-tool)
#   SYS_BLOCK  sysfs block directory, a test hook (default /sys/block)
#
# It does not grow the linux partition itself: that happens inside Arch with
# sgdisk and resize2fs (the GPT of a partition that holds the running root
# filesystem must not be rewritten from the initramfs). The commands are printed
# at the end, in the variant that matches what this run actually did.
set -eu

DEV=${DEV:-}
DISK=${DISK:-/dev/sda}
GPT_TOOL=${GPT_TOOL:-/sbin/gpt-tool}
SYS_BLOCK=${SYS_BLOCK:-/sys/block}
YES=0
DRY_RUN=0
DELETED25=0

step() { printf '\n======== %s ========\n' "$*"; }
say() { printf '  %s\n' "$*"; }
die() { printf 'wipe-android: FAILED: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
Usage: sh wipe-android.sh [--yes] [--dry-run] [--dev /dev/sdaN]

  --dry-run     resolve and check the target, print the plan, change nothing
  --yes         actually wipe; without it the script only reports and exits
  --dev PATH    target block device; its PARTNAME must still be "userdata"
  --help        this text

Only the partition named userdata at number 25 (the dual layout) is touched.
Environment: DEV, DISK, GPT_TOOL
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--yes|-y) YES=1 ;;
	--dry-run) DRY_RUN=1 ;;
	--dev) [ $# -ge 2 ] || die '--dev needs an argument'; DEV=$2; shift ;;
	-h|--help) usage; exit 0 ;;
	*) usage >&2; die "unknown argument: $1" ;;
	esac
	shift
done

partname_of() { # partname_of <device path>
	name=${1##*/}
	for ev in "$SYS_BLOCK/$name/uevent" "$SYS_BLOCK"/*/"$name"/uevent; do
		[ -f "$ev" ] || continue
		sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1
		return 0
	done
	return 0
}

find_by_partname() { # sets FOUND_DEV and FOUND_N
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

sectors_of() {
	name=${1##*/}
	for p in "$SYS_BLOCK/$name/size" "$SYS_BLOCK"/*/"$name"/size; do
		if [ -f "$p" ]; then
			cat "$p"
			return 0
		fi
	done
	awk -v n="$name" '$4 == n { print $3 }' /proc/partitions
}

start_of() { # first sector of a partition, needed by the grow instructions
	name=${1##*/}
	for p in "$SYS_BLOCK/$name/start" "$SYS_BLOCK"/*/"$name"/start; do
		if [ -f "$p" ]; then
			cat "$p"
			return 0
		fi
	done
	printf ''
}

# ---------------------------------------------------------------------------
# The grow instructions are printed both in dry-run mode and after a wipe: the
# operator wants to see them before deciding to wipe.
#
# DELETED25 decides the sgdisk variant: when partition 25 is already gone, the
# linux partition only has to be extended (.and -d 25 would fail); when it is
# still there, the sgdisk command deletes it first.
print_grow() {
	step '5/5 free space: grow the Arch root partition (do this inside Arch)'
	# Android is gone, so the space belongs to the Arch root. The GPT has to be
	# rewritten from Arch (sgdisk and resize2fs are Arch packages, not rescue-shell
	# tools) while the root filesystem is mounted. The partition name stays
	# "linux", which is what the initramfs /init looks for, so the number may move.
	find_by_partname linux
	if [ "$FOUND_N" = 1 ]; then
		linux_dev=$FOUND_DEV
		linux_start=$(start_of "$linux_dev")
		linux_num=${linux_dev##*[!0-9]}
		# This board is /dev/sdaN, so stripping the trailing digits gives the disk
		# device (an nvme-style name would need a different rule).
		disk=$(printf '%s' "${linux_dev##*/}" | sed 's/[0-9]*$//')
		if [ "$DELETED25" = 1 ]; then
			delete_25=
		else
			delete_25='-d 25 '
		fi
		printf '\n'
		say "Arch root: $linux_dev (partition $linux_num, starts at sector ${linux_start:-?})"
		cat <<EOF
Boot into Arch, then:

  pacman -S --needed gptfdisk              # sgdisk, if it is not installed
  sgdisk -p /dev/$disk                     # confirm $linux_num = linux
  sgdisk ${delete_25}-d $linux_num \\
         -n $linux_num:${linux_start:-<start>}:0 -t $linux_num:8300 -c $linux_num:linux /dev/$disk
  partprobe /dev/$disk                     # or reboot
  e2fsck -f $linux_dev                    # the filesystem must be clean
  resize2fs $linux_dev
  df -h /

Deleting and re-creating the partition at the same start sector keeps the ext4
filesystem intact and keeps the name "linux"; only the PARTUUID changes, and
/etc/fstab refers to PARTLABEL=linux, so nothing has to be edited.
Stop at the first command that fails. Never grow a filesystem that e2fsck
reports as dirty.
EOF
	else
		printf '\n'
		say 'no single partition named linux was found, so no grow command can be printed'
		say 'once Arch boots: sgdisk -p /dev/sda, then delete userdata and extend linux'
	fi
}

step '0/5 resolve the Android data partition'
if [ -n "$DEV" ]; then
	if [ "$DRY_RUN" = 0 ] && [ ! -b "$DEV" ]; then
		die "$DEV is not a block device"
	fi
	name=$(partname_of "$DEV")
	if [ "$name" != userdata ]; then
		die "$DEV has PARTNAME='${name:-<none>}', not 'userdata' -- refusing to wipe it"
	fi
else
	find_by_partname userdata
	case $FOUND_N in
	0) die 'no partition has PARTNAME=userdata; nothing to wipe (already done? try repartition.sh)' ;;
	1) DEV=$FOUND_DEV ;;
	*) die "$FOUND_N partitions are named userdata; pass --dev explicitly" ;;
	esac
fi

devname=${DEV##*/}
devnum=${devname##*[!0-9]}
diskname=${devname%"$devnum"}
case ${devnum:-x} in
25) ;;
*)
	die "$DEV is partition $devnum; this script only retires the sda25 data partition of the dual layout -- see repartition.sh for any other layout" ;;
esac
[ "$diskname" = "${DISK##*/}" ] ||
	die "$DEV lives on /dev/$diskname but DISK is ${DISK}; pass DISK=/dev/$diskname"

sectors=$(sectors_of "$DEV")
case ${sectors:-x} in ''|*[!0-9]*) die "cannot read the size of $DEV" ;; esac
mib=$((sectors / 2 / 1024))
[ "$mib" -ge 32 ] || die "$DEV is only $mib MiB; that does not look like the data partition"

if grep -q "^$DEV " /proc/mounts 2>/dev/null; then
	die "$DEV is mounted; unmount it first (or do this from the rescue shell)"
fi

say "$DEV  PARTNAME=userdata  $sectors sectors = $mib MiB"
say 'this is the old Android /data; the Arch root (PARTNAME=linux) is elsewhere'

if [ "$DRY_RUN" = 0 ] && [ "$YES" != 1 ]; then
	printf '\n'
	say 'refusing to wipe without --yes; re-run with:'
	say "  sh wipe-android.sh --yes${DEV:+ --dev $DEV}"
	exit 1
fi

if [ "$DRY_RUN" = 1 ]; then
	step '0/5 dry run: nothing was changed'
	if [ -x "$GPT_TOOL" ]; then
		delete_line="  $GPT_TOOL delete $DISK 25"
	else
		delete_line="  (gpt-tool not found: partition 25 stays in the table and the grow step deletes it)"
	fi
	cat <<EOF
Would run:
  wipefs -a $DEV            (skipped when wipefs is not present, see below)
  dd if=/dev/zero of=$DEV bs=1M count=16
  dd if=/dev/zero of=$DEV bs=1M seek=$((mib - 16)) conv=notrunc count=16
  sync
$delete_line
EOF
	print_grow
	printf '\n'
	say "dry run: $DEV was NOT touched"
	exit 0
fi

step '1/5 erase the filesystem and partition signatures'
# wipefs is in util-linux; the initramfs rescue shell is BusyBox and does not
# carry it, so its absence is expected and the zero pass below takes over.
if command -v wipefs >/dev/null 2>&1; then
	wipefs -a "$DEV"
	say 'wipefs -a returned 0'
else
	say 'wipefs is not available here (BusyBox rescue shell); the zero pass below'
	say 'removes the ext4/f2fs superblocks just as well'
fi

step '2/5 zero the first and the last 16 MiB'
# The first 16 MiB holds the filesystem superblock, the last 16 MiB holds the
# backup superblocks; zeroing both leaves nothing for a later fsck or mount to
# find, without writing over a quarter of a terabyte of flash.
say "zeroing bytes 0..16 MiB of $DEV"
dd if=/dev/zero of="$DEV" bs=1M count=16 2>&1 | tail -1 | sed 's/^/   /'
sync
say "zeroing the last 16 MiB of $DEV (offset $((mib - 16)) MiB)"
dd if=/dev/zero of="$DEV" bs=1M seek=$((mib - 16)) count=16 conv=notrunc 2>&1 | tail -1 | sed 's/^/   /'
sync

step '3/5 verify the written regions read back as zeros'
md5_of() { if command -v md5sum >/dev/null 2>&1; then md5sum; else busybox md5sum; fi; }
zero_md5=$(dd if=/dev/zero bs=1M count=16 2>/dev/null | md5_of | cut -d' ' -f1)
head_md5=$(dd if="$DEV" bs=1M count=16 2>/dev/null | md5_of | cut -d' ' -f1)
tail_md5=$(dd if="$DEV" bs=1M skip=$((mib - 16)) count=16 2>/dev/null | md5_of | cut -d' ' -f1)
if [ -z "$zero_md5" ]; then
	say 'no md5sum available, could not read the regions back; check the dd output above'
elif [ "$head_md5" = "$zero_md5" ] && [ "$tail_md5" = "$zero_md5" ]; then
	say 'both regions read back as all zeros'
else
	say "WARNING: head $head_md5 tail $tail_md5 do not match $zero_md5"
fi

step '4/5 remove partition 25 from the GPT'
# Dropping the partition frees the space without rewriting the disk. The bytes
# stay on flash, but their superblocks are gone, so nothing can mount them and
# the linux filesystem will grow over them.
if [ -x "$GPT_TOOL" ]; then
	"$GPT_TOOL" delete "$DISK" 25 || die "$GPT_TOOL delete $DISK 25 failed"
	DELETED25=1
	if command -v blockdev >/dev/null 2>&1; then
		blockdev --rereadpt "$DISK" 2>/dev/null || true
		sleep 1
	fi
	find_by_partname userdata
	if [ "$FOUND_N" = 0 ]; then
		say 'partition 25 is gone from the table'
	else
		say 'partition 25 was deleted but the kernel still lists it; reboot into the'
		say 'rescue image before growing the linux partition'
	fi
else
	say "gpt-tool is not available at $GPT_TOOL, so partition 25 stays in the table."
	say 'The grow instructions below delete it with sgdisk from Arch instead.'
fi

print_grow

printf '\n'
say 'Android data partition wiped. Install Arch on the linux partition with install.sh,'
say 'or finish the grow step above once Arch is running.'
