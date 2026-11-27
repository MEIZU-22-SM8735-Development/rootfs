#!/bin/sh
# Turn the Arch tar.gz into newc cpio on stdout. Must run under fakeroot: the
# unpack has to record root:root ownership and we are an ordinary user.
#
#     fakeroot sh tools/mkrootfs-cpio.sh <downloads dir> > /tmp/rootfs.cpio
#
# Why not `bsdtar --format=newc` directly: measured 2026-11-13, libarchive's
# newc writer mangles tar hard-link entries -- 1833 of 49117 entries came out
# with only the permission bits in the mode field (for example 0o644), no file
# type bits and size 0, and their ino collided with no earlier entry because the
# linkname information was already lost. BusyBox cpio aborts on such an entry
# with "unrecognized file type".
#
# BusyBox cpio does not restore hard links either (it ignores nlink/ino), so the
# only safe shape is "one inode per path, each with its own data": unpack, break
# up every file with nlink>1, then pack with GNU cpio. The amount is small (man
# page aliases and zoneinfo, a few MB).
set -eu

usage() {
	cat <<'EOF'
Usage: fakeroot sh tools/mkrootfs-cpio.sh <downloads dir> > rootfs.cpio

Unpacks <downloads dir>/ArchLinuxARM-aarch64-latest.tar.gz, breaks up hard
links (BusyBox cpio does not restore them) and writes a newc cpio stream to
stdout. It must run under fakeroot so the entries are recorded as root:root.

Normally called by prepare.sh; run it by hand only when debugging the archive.

Environment: TARBALL (default ArchLinuxARM-aarch64-latest.tar.gz),
             WORK (kind of scratch dir, default <downloads dir>/build)
EOF
}

case ${1:-} in
-h|--help) usage; exit 0 ;;
'') usage >&2; exit 1 ;;
esac
[ $# -eq 1 ] || { usage >&2; exit 1; }
DL=$1
TARBALL=${TARBALL:-ArchLinuxARM-aarch64-latest.tar.gz}
WORK=${WORK:-$DL/build}

rm -rf "$WORK"
mkdir -p "$WORK/root"

echo "  unpacking $(basename "$TARBALL") ..." >&2
tar -xzf "$DL/$TARBALL" -C "$WORK/root"

cd "$WORK/root"
echo "  top level entries: $(ls -A | grep -c .)" >&2

# Hard-link semantics cannot be preserved on the unpacking side (that is BusyBox
# cpio), so expand them. xargs rather than a for loop: file names may contain
# spaces.
before=$(find . -type f -links +1 | grep -c . || true)
find . -type f -links +1 -print0 |
	xargs -0 -r sh -c 'for f; do cp -p "$f" "$f.__detmp" && mv "$f.__detmp" "$f"; done' sh
after=$(find . -type f -links +1 | grep -c . || true)
echo "  hard links: expanded $before files, $after left (must be 0)" >&2

find . -print0 | cpio --null -o -H newc 2>/dev/null
