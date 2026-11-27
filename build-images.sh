#!/bin/sh
#
# build-images.sh -- build both boot images from the current kernel tree:
#
#   downloads/ARCH-RESCUE.img   command line carries m2582.rootfs=none; the
#                               initramfs skips the root filesystem and gives a
#                               rescue shell on the serial console
#   downloads/ARCH-NORMAL.img   the normal image that mounts the Arch root
#
# Both are the same kernel and the same initramfs; only the baked-in command
# line differs. A separate rescue image is needed because CONFIG_CMDLINE_FORCE=y
# makes the command line part of Image: there is no way to add a word at boot.
#
# The images are built here and now from the kernel tree -- there is no
# pre-built image in this repository. The build is delegated to the sibling
# tools repository, which owns build-kernel.sh and pack-boot.py.
#
# Requirements:
#   KERNEL_TOOLS   directory of the tools repository (default ../tools) with
#                  build-kernel.sh and pack-boot.py
#   OEM_BOOT       your own stock boot.img of the same firmware. Required: it
#                  is the AVB header/footer donor for pack-boot.py. The
#                  replacement image is unsigned, so the device has to be
#                  unlocked with verification disabled.
#
# Usage:
#   OEM_BOOT=/path/to/stock-boot.img sh build-images.sh
#   OEM_BOOT=... sh build-images.sh --no-kernel   # re-pack the last build only
#   sh build-images.sh --help
#
# Environment: KERNEL_TOOLS, OEM_BOOT, OUTPUT (default <repo>/downloads), JOBS
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
KERNEL_TOOLS=${KERNEL_TOOLS:-$repo/../tools}
OEM_BOOT=${OEM_BOOT:-}
OUTPUT=${OUTPUT:-$repo/downloads}
BUILD_KERNEL=1

RESCUE=$OUTPUT/ARCH-RESCUE.img
NORMAL=$OUTPUT/ARCH-NORMAL.img

say() { printf '  %s\n' "$*"; }
die() { printf 'build-images: FAILED: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
Usage: OEM_BOOT=<stock boot.img> sh build-images.sh [--no-kernel]

  (no option)   rebuild the kernel twice (rescue and normal) and pack both
  --no-kernel   skip the kernel build; only re-pack the existing build
  --help        this text

Environment: KERNEL_TOOLS (default ../tools), OEM_BOOT (required), OUTPUT
EOF
}

while [ $# -gt 0 ]; do
	case $1 in
	--no-kernel) BUILD_KERNEL=0 ;;
	-h|--help) usage; exit 0 ;;
	*) usage >&2; die "unknown argument: $1" ;;
	esac
	shift
done

step() { printf '\n======== %s ========\n' "$*"; }

step '0/5 check the inputs'
[ -f "$KERNEL_TOOLS/build-kernel.sh" ] ||
	die "$KERNEL_TOOLS/build-kernel.sh not found -- clone the tools repository next to this one and point KERNEL_TOOLS at it"
[ -f "$KERNEL_TOOLS/pack-boot.py" ] ||
	die "$KERNEL_TOOLS/pack-boot.py not found -- is KERNEL_TOOLS the tools repository root?"
say "tools repository: $KERNEL_TOOLS"
[ -n "$OEM_BOOT" ] ||
	die 'OEM_BOOT is required: pass your own stock boot.img (same firmware) with OEM_BOOT=/path/boot.img'
[ -f "$OEM_BOOT" ] || die "OEM_BOOT=$OEM_BOOT does not exist"
say "AVB donor:       $OEM_BOOT ($(wc -c <"$OEM_BOOT") bytes)"

# Only match a real build process by its full path; matching on the script name
# alone would also match this script's own command line and never finish.
busy=$(pgrep -af 'build-kernel\.sh' | grep -v -e 'build-images' -e pgrep || true)
if [ -n "$busy" ]; then
	printf 'build-images: FAILED: another kernel build is running (never build twice concurrently):\n' >&2
	printf '%s\n' "$busy" >&2
	exit 1
fi

mkdir -p "$OUTPUT"

if [ "$BUILD_KERNEL" = 1 ]; then
	step '1/5 build the rescue kernel (EXTRA=m2582.rootfs=none)'
	EXTRA='m2582.rootfs=none' sh "$KERNEL_TOOLS/build-kernel.sh"
else
	step '1/5 kernel build skipped (--no-kernel)'
fi

step '2/5 pack the rescue image'
python3 "$KERNEL_TOOLS/pack-boot.py" --output "$RESCUE" --original "$OEM_BOOT"

if [ "$BUILD_KERNEL" = 1 ]; then
	step '3/5 build the normal kernel'
	sh "$KERNEL_TOOLS/build-kernel.sh"
else
	step '3/5 kernel build skipped (--no-kernel)'
fi

step '4/5 pack the normal image'
python3 "$KERNEL_TOOLS/pack-boot.py" --output "$NORMAL" --original "$OEM_BOOT"

step '5/5 check the two images'
for f in "$RESCUE" "$NORMAL"; do
	[ -f "$f" ] || die "missing $f"
	printf '  %-44s %s bytes  build=%s\n' "$f" "$(wc -c <"$f")" \
		"$(strings "$f" | grep -o 'meizu.build=[0-9-]*' | head -1)"
done
if ! strings "$RESCUE" | grep -q 'm2582.rootfs=none'; then
	die 'the rescue image does not carry m2582.rootfs=none -- it would not reach the rescue shell'
fi
say 'rescue image:   carries m2582.rootfs=none'
if strings "$NORMAL" | grep -q 'm2582.rootfs=none'; then
	die 'the normal image carries m2582.rootfs=none -- flashing it would never mount the root filesystem'
fi
say 'normal image:   does not carry it'

printf '\n'
say 'Both images are ready:'
say "  $RESCUE   flash this first (README.md step 2)"
say "  $NORMAL   flash this after install.sh has unpacked the root filesystem"
say 'Flash both slots: fastboot flash boot_a <img> && fastboot flash boot_b <img>'
