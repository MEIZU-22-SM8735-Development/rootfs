#!/bin/sh
#
# fetch-rootfs.sh -- fetch and verify the two upstream inputs of the root filesystem:
#
#   ArchLinuxARM-aarch64-latest.tar.gz   Arch Linux ARM aarch64 root filesystem
#   mesa-26.2.6.tar.xz                   Mesa source release we patch for the Adreno 825
#
# Both files are pinned by sha256. The ALARM tarball is a rolling release served
# from a fixed URL, and a Mesa point release is fixed but its archive can still be
# replaced; pinning keeps a rootfs built today identical to one built next month.
#
# Why the rootfs is fetched as a tarball and never as a ready-made ext4 image:
# this board's ABL cannot flash a multi-gigabyte ext4 image (fastboot reports
# "Invalid sparse file format at header magic" for the 2 GB one and stalls for
# hours on FILL-encoded large ones). The root filesystem is delivered as a newc
# cpio and unpacked on the device -- see README.md, "Why not a disk image".
#
# Usage:
#   sh fetch-rootfs.sh              download what is missing, then verify both files
#   sh fetch-rootfs.sh --check      verify the local copies only, never a download
#   sh fetch-rootfs.sh --help
#
# Environment:
#   DOWNLOADS=<dir>        where the archives are kept (default: <repo>/downloads)
#   PROXY=<url>            HTTP(S) proxy for the transfer; default
#                          http://127.0.0.1:20171, and PROXY= (empty) goes direct
#   ROOTFS_URL=<url>       override the pinned rootfs URL
#   ROOTFS_SHA256=<hex>    override the pinned rootfs digest
#   MESA_URL=<url>         override the pinned Mesa URL
#   MESA_SHA256=<hex>      override the pinned Mesa digest
#   MESA_VER=<version>     Mesa version used for the default file name and URL
#   ROOTFS_FILE=<name>     local file name for the rootfs archive
#   MESA_FILE=<name>       local file name for the Mesa archive
#
# Exit status: 0 when both files are present and match their pinned digest.
set -eu

repo=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
DL=${DOWNLOADS:-$repo/downloads}

PROXY=${PROXY-http://127.0.0.1:20171}
MESA_VER=${MESA_VER:-26.2.6}

ROOTFS_FILE=${ROOTFS_FILE:-ArchLinuxARM-aarch64-latest.tar.gz}
ROOTFS_URL=${ROOTFS_URL:-http://os.archlinuxarm.org/os/ArchLinuxARM-aarch64-latest.tar.gz}
ROOTFS_SHA256=${ROOTFS_SHA256:-42a4eeaa038994ffd31fa173256ef2f0ef511358eeb41b9ea1f8626391b9b319}

MESA_FILE=${MESA_FILE:-mesa-$MESA_VER.tar.xz}
MESA_URL=${MESA_URL:-https://archive.mesa3d.org/mesa-$MESA_VER.tar.xz}
MESA_SHA256=${MESA_SHA256:-b9436b3e1a8be76fbd4823dc884f90596ab7c6ac5e1867a305e66ffccfb31a92}

say() { printf '%s\n' "$*"; }
die() { printf 'fetch-rootfs: %s\n' "$*" >&2; exit 1; }

usage() {
	cat <<'EOF'
Usage: sh fetch-rootfs.sh [--check]

  (no option)   download the archives that are missing, then verify both
  --check       verify the local copies only; never touches the network
  --help        this text

Environment: DOWNLOADS, PROXY, ROOTFS_URL, ROOTFS_SHA256,
             MESA_URL, MESA_SHA256, MESA_VER, ROOTFS_FILE, MESA_FILE
EOF
}

mode=download
case "${1:-}" in
'' ) ;;
--check) mode=check ;;
-h|--help) usage; exit 0 ;;
*) usage >&2; die "unknown argument: $1" ;;
esac
[ $# -le 1 ] || { usage >&2; die "too many arguments"; }

sha_of() { sha256sum "$1" | cut -d' ' -f1; }

# check_one <file> <sha256>: print one line, return 0 on a match.
check_one() {
	file=$1 sha=$2
	if [ ! -f "$DL/$file" ]; then
		printf '  %-38s MISSING\n' "$file"
		return 1
	fi
	got=$(sha_of "$DL/$file")
	size=$(wc -c <"$DL/$file")
	if [ "$got" = "$sha" ]; then
		printf '  %-38s ok  %12s bytes  sha256 %s\n' "$file" "$size" "$got"
		return 0
	fi
	printf '  %-38s MISMATCH\n    expected %s\n    got      %s\n' \
		"$file" "$sha" "$got"
	return 1
}

curl_get() { # curl_get <output-file> <url>, resumable
	if [ -n "$PROXY" ]; then
		curl -f -L --retry 3 -C - --proxy "$PROXY" -# -o "$1" "$2"
	else
		curl -f -L --retry 3 -C - -# -o "$1" "$2"
	fi
}

# download_one <file> <url> <sha256>: leave a verified archive in $DL.
download_one() {
	file=$1 url=$2 sha=$3
	dest=$DL/$file
	part=$dest.part
	if [ -f "$dest" ]; then
		if [ "$(sha_of "$dest")" = "$sha" ]; then
			say "== $file is already present and verified"
			return 0
		fi
		die "$dest exists but its sha256 is not the pinned one;" \
			"remove it and run this script again"
	fi
	say "== downloading $file from $url"
	curl_get "$part" "$url"
	got=$(sha_of "$part")
	[ "$got" = "$sha" ] || {
		die "$file: downloaded file has sha256 $got, expected $sha"
	}
	mv -f "$part" "$dest"
	say "   verified $(wc -c <"$dest") bytes"
}

if [ "$mode" = check ]; then
	say "== check mode: verifying the local copies only (no download)"
	say "   directory: $DL"
else
	command -v curl >/dev/null 2>&1 || die 'curl is required'
	mkdir -p "$DL"
	download_one "$ROOTFS_FILE" "$ROOTFS_URL" "$ROOTFS_SHA256"
	download_one "$MESA_FILE" "$MESA_URL" "$MESA_SHA256"
	say ''
	say '== verify'
fi

rc=0
check_one "$ROOTFS_FILE" "$ROOTFS_SHA256" || rc=1
check_one "$MESA_FILE" "$MESA_SHA256" || rc=1
[ "$rc" -eq 0 ] || die 'inputs are missing or do not match; see above'

if [ "$mode" = download ]; then
	say ''
	say '== what is inside the rootfs archive (informational)'
	if command -v bsdtar >/dev/null 2>&1; then
		bsdtar -tf "$DL/$ROOTFS_FILE" | head -6 | sed 's/^/   /'
		bsdtar -xOf "$DL/$ROOTFS_FILE" ./etc/os-release 2>/dev/null | sed 's/^/   /' || true
	else
		say '   (install bsdtar/libarchive to print the archive listing)'
	fi
fi

say ''
say "both inputs verified in $DL"
