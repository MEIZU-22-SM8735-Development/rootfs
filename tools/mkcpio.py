#!/usr/bin/env python3
"""Pass a newc cpio stream through, insert a directory tree, then write TRAILER.

Why this tool exists: the board's initramfs BusyBox has no tar applet (see the
applet list in the tools repository's build-initramfs.py); the rescue shell only
has cpio, gzip and wget. The root filesystem therefore has to be delivered as
newc cpio, while upstream Arch Linux ARM only publishes tar.gz. bsdtar can turn
the format into newc on the host while preserving uid/gid, modes, symlinks and
device nodes, but it has nowhere to put the few files we add ourselves, hence
this append step.

Not "cpio -o and then cat": a newc stream ends with the entry named TRAILER!!!
and BusyBox cpio stops reading at it, so concatenating two archives silently
drops the second one. The TRAILER of the first stream has to be cut out, our
entries inserted, and a single TRAILER written at the end.

Usage:
    bsdtar -cf - --format=newc @rootfs.tar.gz \\
        | python3 mkcpio.py --extras payload --root-name root/arch-bringup \\
        > rootfs.cpio
    gzip -6 rootfs.cpio

Every entry of --extras DIR appears under --root-name in the archive, owned by
root:root (uid 0 / gid 0); modes and mtimes come from the host.
"""

import argparse
import os
import stat
import sys

MAGIC = b"070701"
HDR_LEN = 110
TRAILER = b"TRAILER!!!"


def _parse_header(buf):
    """newc header: 6-byte magic plus 13 fields of 8 hex digits."""
    if buf[:6] not in (MAGIC, b"070702"):
        raise SystemExit(f"mkcpio: not a newc archive (magic={buf[:6]!r})")
    return [int(buf[6 + i * 8:14 + i * 8], 16) for i in range(13)]


def _read_exact(stream, n):
    """Return n bytes, or None at EOF. A pipe read(n) may return short."""
    if n == 0:
        return b""
    chunks = []
    left = n
    while left:
        b = stream.read(left)
        if not b:
            return None if left == n else b"".join(chunks)
        chunks.append(b)
        left -= len(b)
    return b"".join(chunks)


def _pad(n):
    return (4 - (n % 4)) % 4


class Emitter:
    """Write entries in newc format."""

    def __init__(self, out):
        self.out = out
        self.ino = 1
        self.bytes = 0

    def entry(self, name, mode, uid, gid, nlink, mtime, data, rdev=0):
        name_b = name.encode() + b"\0"
        fields = (
            self.ino, mode & 0xFFFFFFFF, uid, gid, nlink, int(mtime),
            len(data),
            (rdev >> 8) & 0xFF, rdev & 0xFF, (rdev >> 8) & 0xFF, rdev & 0xFF,
            len(name_b), 0,
        )
        head = MAGIC + b"".join(b"%08X" % f for f in fields)
        assert len(head) == HDR_LEN, len(head)
        self.out.write(head)
        self.out.write(name_b)
        self.out.write(b"\0" * _pad(HDR_LEN + len(name_b)))
        if data:
            self.out.write(data)
            self.out.write(b"\0" * _pad(len(data)))
        self.ino += 1
        self.bytes += len(data)

    def trailer(self):
        self.entry(TRAILER.decode(), 0, 0, 0, 1, 0, b"")


def copy_through(inp, out):
    """Copy a newc stream to the output without its TRAILER. Returns bytes copied."""
    copied = 0
    while True:
        hdr = _read_exact(inp, HDR_LEN)
        if hdr is None:
            break
        if len(hdr) != HDR_LEN:
            raise SystemExit(f"mkcpio: truncated header (read {len(hdr)} bytes)")
        fields = _parse_header(hdr)
        filesize, namesize = fields[6], fields[11]
        name = _read_exact(inp, namesize)
        name_pad = _read_exact(inp, _pad(HDR_LEN + namesize))
        if name is None or name_pad is None:
            raise SystemExit("mkcpio: truncated entry name")
        if name.rstrip(b"\0") == TRAILER:
            return copied
        data = _read_exact(inp, filesize)
        data_pad = _read_exact(inp, _pad(filesize))
        if data is None or data_pad is None:
            raise SystemExit(f"mkcpio: truncated data for entry {name!r}")
        out.write(hdr)
        out.write(name)
        out.write(name_pad)
        out.write(data)
        out.write(data_pad)
        copied += HDR_LEN + namesize + len(name_pad) + filesize + len(data_pad)
    return copied


def add_tree(em, root, prefix, mtime_default=0):
    """Add a host directory tree to the archive, owned by root:root."""
    root = os.path.abspath(root)
    st = os.lstat(root)
    em.entry(prefix, stat.S_IFDIR | 0o755, 0, 0, 2, st.st_mtime, b"")
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames.sort()
        for name in sorted(dirnames):
            full = os.path.join(dirpath, name)
            st = os.lstat(full)
            if os.path.islink(full):
                continue
            rel = os.path.relpath(full, root)
            em.entry(f"{prefix}/{rel}", stat.S_IFDIR | 0o755, 0, 0, 2,
                     st.st_mtime, b"")
        for name in sorted(filenames):
            full = os.path.join(dirpath, name)
            rel = os.path.relpath(full, root)
            st = os.lstat(full)
            mode = st.st_mode
            if stat.S_ISLNK(mode):
                data = os.readlink(full).encode()
                em.entry(f"{prefix}/{rel}", stat.S_IFLNK | 0o777, 0, 0, 1,
                         st.st_mtime, data)
            elif stat.S_ISREG(mode):
                with open(full, "rb") as fh:
                    data = fh.read()
                em.entry(f"{prefix}/{rel}", stat.S_IFREG | (mode & 0o7777),
                         0, 0, 1, st.st_mtime, data)
            elif stat.S_ISCHR(mode) or stat.S_ISBLK(mode):
                em.entry(f"{prefix}/{rel}", mode & 0xFFFF, 0, 0, 1,
                         st.st_mtime, b"", rdev=st.st_rdev)
            else:
                print(f"mkcpio: skipping special file {full}", file=sys.stderr)


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--extras", help="directory tree to append")
    ap.add_argument("--root-name", default="root/arch-bringup",
                    help="parent path of the appended entries (default: root/arch-bringup)")
    ap.add_argument("--out", help="output file (default: stdout)")
    a = ap.parse_args()

    out = open(a.out, "wb") if a.out else sys.stdout.buffer
    try:
        copied = copy_through(sys.stdin.buffer, out)
        em = Emitter(out)
        extra_bytes = 0
        if a.extras:
            before = em.bytes
            add_tree(em, a.extras, a.root_name)
            extra_bytes = em.bytes - before
        em.trailer()
        out.flush()
    finally:
        if a.out:
            out.close()
    print(f"mkcpio: passed through {copied} bytes, appended {extra_bytes} bytes "
          f"of custom files", file=sys.stderr)


if __name__ == "__main__":
    main()
