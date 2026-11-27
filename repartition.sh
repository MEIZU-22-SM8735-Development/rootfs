#!/bin/sh
#
# repartition.sh -- put the GPT of the phone into the layout this project needs.
#
# The initramfs /init and install.sh both find the root filesystem by GPT
# partition name: the partition must be called "linux". Two starting points
# exist on this hardware:
#
#   dual layout (previous installs)
#     sda24  PARTNAME=linux     Arch root filesystem
#     sda25  PARTNAME=userdata  retired Android /data
#
#   stock phone (never installed Linux)
#     sda24  PARTNAME=userdata  the only data partition, no sda25
#
# On a stock phone there is no partition named linux, so partition 24 has to be
# adopted (renamed) before install.sh can use it. That rename keeps the
# partition and its contents in place; install.sh formats it afterwards, and the
# stock layout has nowhere else to put the root filesystem anyway.
#
# This script only ever mutates partition 24 and partition 25. Every change
# needs its own explicit flag, and the table is printed before and after.
#
# Usage:
#   sh repartition.sh                    report the layout, change nothing
#   sh repartition.sh --adopt-userdata    stock phone: rename sda24 userdata -> linux
#   sh repartition.sh --wipe-userdata     dual layout: delete the sda25 data partition
#   sh repartition.sh --dry-run [flag]    print what would run, change nothing
#   sh repartition.sh --help
#
# The GPT is edited with the static helper that the initramfs carries at
# /sbin/gpt-tool (gptfdisk and friends are not available in the rescue shell):
#
#   gpt-tool list   <disk>
#   gpt-tool rename <disk> <num> <name>
#   gpt-tool delete <disk> <num>
#
# Environment:
#   DISK       whole-disk device (default /dev/sda)
#   GPT_TOOL   path of the static GPT helper (default /sbin/gpt-tool)
#   SYS_BLOCK  sysfs block directory, a test hook (default /sys/block)
#
# Run it in the initramfs rescue shell (boot the rescue image) with nothing
# mounted, then install with install.sh. wipe-android.sh is the heavier variant
# that also zeroes the old data before freeing the space.
set -eu

DISK=${DISK:-/dev/sda}
GPT_TOOL=${GPT_TOOL:-/sbin/gpt-tool}
SYS_BLOCK=${SYS_BLOCK:-/sys/block}
DRY_RUN=0
ADOPT=0
WIPE_USERDATA=0

step() { printf '\n======== %s ========\n' "$*"; }
say() { printf '  %s\n' "$*"; }
warn() { printf '  WARNING: %s\n' "$*" >&2; }
die() { printf 'repartition: FAILED: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
Usage: sh repartition.sh [--adopt-userdata | --wipe-userdata] [--dry-run]

  (no flag)         report the current layout and what it would take, change nothing
  --adopt-userdata  stock phone: rename sda24 from "userdata" to "linux"
  --wipe-userdata   dual layout: delete sda25 (the retired Android /data)
  --dry-run         resolve and check, print the commands, change nothing
  --help            this text

Only partitions 24 and 25 are ever touched.
Environment: DISK (default /dev/sda), GPT_TOOL (default /sbin/gpt-tool)
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--adopt-userdata) ADOPT=1 ;;
	--wipe-userdata) WIPE_USERDATA=1 ;;
	--dry-run) DRY_RUN=1 ;;
	-h|--help) usage; exit 0 ;;
	*) usage >&2; die "unknown argument: $1" ;;
	esac
	shift
done
[ "$ADOPT" = 0 ] || [ "$WIPE_USERDATA" = 0 ] ||
	die '--adopt-userdata and --wipe-userdata are mutually exclusive'

diskname=${DISK##*/}

# ---------------------------------------------------------------------------
# sysfs helpers: GPT names are what the initramfs and install.sh look at.
partname_num() { # partname_num <partition number>, prints the PARTNAME or nothing
	for ev in "$SYS_BLOCK/$diskname/$diskname$1/uevent" \
		"$SYS_BLOCK/$diskname$1/uevent"; do
		[ -f "$ev" ] || continue
		sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1
		return 0
	done
	printf ''
}

find_linux_nums() { # print the partition numbers whose PARTNAME is linux
	for ev in "$SYS_BLOCK/$diskname/$diskname"*/uevent; do
		[ -f "$ev" ] || continue
		pn=$(sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1)
		[ "$pn" = linux ] || continue
		d=${ev%/uevent}
		d=${d##*/}
		printf '%s\n' "${d#"$diskname"}"
	done
}

dump_sysfs() {
	for ev in "$SYS_BLOCK/$diskname/$diskname"*/uevent; do
		[ -f "$ev" ] || continue
		d=${ev%/uevent}
		d=${d##*/}
		pn=$(sed -n 's/^PARTNAME=//p' "$ev" 2>/dev/null | head -1)
		dn=$(sed -n 's/^DEVNAME=//p' "$ev" 2>/dev/null | head -1)
		printf '  /dev/%-8s PARTNAME=%-12s (%s)\n' "${dn:-?}" "${pn:-<none>}" "${d#"$diskname"}"
	done
}

show_table() { # show_table <heading>
	say "$1"
	dump_sysfs
	if [ -x "$GPT_TOOL" ]; then
		"$GPT_TOOL" list "$DISK" 2>&1 | sed 's/^/   /' ||
			warn "$GPT_TOOL list $DISK failed"
	fi
}

gpt() { # gpt <args...>
	if [ "$DRY_RUN" = 1 ]; then
		say "would run: $GPT_TOOL $*"
		return 0
	fi
	"$GPT_TOOL" "$@"
}

reread_table() {
	if [ "$DRY_RUN" = 1 ]; then
		say "would run: blockdev --rereadpt $DISK"
		return 0
	fi
	if command -v blockdev >/dev/null 2>&1; then
		blockdev --rereadpt "$DISK" 2>/dev/null || true
		sleep 1
	else
		warn 'blockdev is not available; the kernel keeps the old table until the next boot'
	fi
}

# ---------------------------------------------------------------------------
step '0/4 read the current partition table'
[ -d "$SYS_BLOCK/$diskname" ] || die "no block device $DISK (looked under $SYS_BLOCK/$diskname)"
if [ "$DRY_RUN" = 0 ] && [ ! -x "$GPT_TOOL" ]; then
	die "GPT helper not found at $GPT_TOOL -- it ships in the initramfs; boot the rescue image from a current initramfs build, or set GPT_TOOL"
fi
say "disk: $DISK   GPT helper: $GPT_TOOL"
show_table 'current layout (sysfs names, then gpt-tool list):'

linux_nums=$(find_linux_nums | tr '\n' ' ')
num24=$(partname_num 24)
num25=$(partname_num 25)

# ---------------------------------------------------------------------------
step '1/4 decide what this layout needs'
if [ -n "$linux_nums" ]; then
	set -- $linux_nums
	[ $# -eq 1 ] || die "$# partitions are named linux ($linux_nums); this script only understands one-- fix the table by hand"
	linux_num=$1
	say "partition named linux: /dev/$diskname$linux_num"
	if [ "$linux_num" != 24 ] && [ "$linux_num" != 25 ]; then
		warn "the linux partition is number $linux_num, not 24 or 25"
		say 'this script only edits partitions 24 and 25, so it will not touch the table;'
		say 'run install.sh, which accepts any partition named linux'
		[ "$ADOPT" = 0 ] || warn '--adopt-userdata is not needed: linux already exists'
		printf '\n'
		say 'layout already usable: nothing to do'
		exit 0
	fi
	if [ "$ADOPT" = 1 ]; then
		say '--adopt-userdata: not needed, a partition named linux already exists'
	fi
	if [ "$num25" = userdata ]; then
		if [ "$WIPE_USERDATA" = 1 ]; then
			ACTION='delete sda25'
			ACTION_TEXT="delete partition 25 (the retired Android data partition)"
		else
			ACTION=
			ACTION_TEXT=
			printf '\n'
			say 'partition 25 is still the retired Android data partition'
			say 'pass --wipe-userdata to delete it, or leave it and grow the linux'
			say 'partition into that space later (README.md step 5.8)'
		fi
	elif [ -n "$num25" ]; then
		ACTION=
		ACTION_TEXT=
		warn "partition 25 is PARTNAME=$num25, not userdata; leaving it alone"
	else
		ACTION=
		ACTION_TEXT=
		say 'no partition 25: the Android data partition is already gone'
	fi
	LAYOUT='dual'
elif [ "$num24" = userdata ] && [ -z "$num25" ]; then
	LAYOUT='stock'
	say 'stock phone layout detected: sda24 is PARTNAME=userdata, there is no sda25'
	if [ "$WIPE_USERDATA" = 1 ]; then
		die '--wipe-userdata is for the dual layout; a stock phone has no partition 25 to delete'
	fi
	if [ "$ADOPT" = 1 ]; then
		ACTION='rename sda24'
		ACTION_TEXT='rename partition 24 from "userdata" to "linux" (contents are kept; install.sh formats it next)'
	else
		printf '\n'
		say 'no partition is named linux, so the initramfs and install.sh cannot find a root filesystem.'
		say 'pass --adopt-userdata to rename partition 24 to "linux", then run install.sh.'
		exit 1
	fi
else
	printf '\n'
	die "unrecognised layout (sda24='${num24:-<missing>}', sda25='${num25:-<missing>}', linux='${linux_nums:-<none>}'); this script only handles the stock layout (sda24=userdata, no sda25) and the dual layout (sda24=linux, sda25=userdata)"
fi

# ---------------------------------------------------------------------------
step '2/4 apply the change'
if [ -z "${ACTION:-}" ]; then
	say 'no change needed'
else
	say "$ACTION_TEXT"
	case $ACTION in
	'delete sda25')
		[ "$num25" = userdata ] || die 'internal: refusing to delete a partition that is not userdata'
		gpt delete "$DISK" 25
		;;
	'rename sda24')
		[ "$num24" = userdata ] || die 'internal: refusing to rename a partition that is not userdata'
		gpt rename "$DISK" 24 linux
		;;
	*) die "internal: unknown action $ACTION" ;;
	esac
	reread_table
	if [ "$DRY_RUN" = 1 ]; then
		printf '\n'
		say "dry run: $DISK was NOT modified"
		exit 0
	fi
	show_table 'layout after the change:'
fi

# ---------------------------------------------------------------------------
step '3/4 verify the kernel sees the new names'
if [ -z "${ACTION:-}" ]; then
	say 'nothing changed, nothing to verify'
else
	case $ACTION in
	'delete sda25')
		if [ -n "$(partname_num 25)" ]; then
			warn 'partition 25 is still visible: reboot into the rescue image and re-run this script'
		else
			say 'partition 25 is gone'
		fi
		;;
	'rename sda24')
		if [ "$(partname_num 24)" = linux ]; then
			say 'partition 24 is now named linux'
		else
			warn "partition 24 still reads PARTNAME='$(partname_num 24)': reboot into the rescue image and re-run this script"
		fi
		;;
	esac
fi

# ---------------------------------------------------------------------------
step '4/4 next'
printf '\n'
say 'The layout is ready. Continue with install.sh:'
say '  wget -q http://192.168.42.2:8000/install.sh -O /tmp/install.sh'
say '  sh /tmp/install.sh --dry-run'
say '  sh /tmp/install.sh'
if [ "$WIPE_USERDATA" = 1 ] && [ "$LAYOUT" = dual ]; then
	printf '\n'
	say 'The old data partition is gone from the table but its bytes are still on'
	say 'the flash; nothing will mount it and the linux filesystem will grow over it.'
fi
if [ "$LAYOUT" = stock ] && [ "$ACTION" = 'rename sda24' ]; then
	printf '\n'
	say 'install.sh formats partition 24 next, so the stock Android data on it is'
	say 'lost. That is the point of adopting it: this phone runs one system.'
fi
