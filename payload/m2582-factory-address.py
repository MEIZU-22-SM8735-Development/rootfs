#!/usr/bin/env python3
"""Read per-device factory MAC records from Meizu MZKV without writing it."""

import argparse
import os
from pathlib import Path
import re
import struct
import subprocess
import sys
import time
import zlib


MAGIC = b"MZKV"
BLOCK_SIZE = 4096
SUPER_SIZE = 0x410
RECORD_SIZE = 0x910
VALUE_OFFSET = 0x110
SIGNATURE_HEX_SIZE = 512
KEYS = {
    "bluetooth": b"security.factory.bluetooth.mac\0",
    "wifi": b"security.factory.wifi.mac\0",
}


def mzkv_hash(data):
    """Factory libmzkv.so crc32_hash_algo: CRC32 followed by a 32-bit mix."""
    value = zlib.crc32(data)
    for left, right in ((12, 22), (4, 9), (10, 2)):
        value = (value + (value << left)) & 0xFFFFFFFF
        value ^= value >> right
    value = (value + (value << 7)) & 0xFFFFFFFF
    value = (value >> 15) ^ (value >> 3)
    return (value * 0x9E3779B1) & 0xFFFFFFFF


def checked_crc(data, offset):
    data = bytearray(data)
    expected = struct.unpack_from("<I", data, offset)[0]
    struct.pack_into("<I", data, offset, 0)
    if mzkv_hash(data) != expected:
        raise ValueError("factory MZKV checksum mismatch")


def read_exact(source, offset, size):
    source.seek(offset)
    data = source.read(size)
    if len(data) != size:
        raise ValueError("truncated factory MZKV data")
    return data


def valid_address(address):
    if not re.fullmatch(r"(?:[0-9A-Fa-f]{2}:){5}[0-9A-Fa-f]{2}", address):
        return False
    octets = bytes.fromhex(address.replace(":", ""))
    return not octets[0] & 1 and octets not in (bytes(6), b"\xff" * 6)


def read_factory_address(source, kind="bluetooth"):
    header = read_exact(source, 0, SUPER_SIZE)
    if header[:4] != MAGIC:
        raise ValueError("factory MZKV superblock magic mismatch")
    checked_crc(header, 8)
    slots = struct.unpack_from("<I", header, 4)[0]
    if not 1 <= slots <= 4096:
        raise ValueError("unsupported factory MZKV slot count")

    key = KEYS[kind]
    first = mzkv_hash(key) % slots
    # Match the vendor's bounded linear probing and live/collision bitmaps.
    for probe in range(min(slots, 128)):
        slot = (first + probe) % slots
        bit = 1 << (slot % 8)
        if not header[16 + slot // 8] & bit:
            continue
        if probe and not header[528 + slot // 8] & bit:
            continue
        record = read_exact(source, (slot + 2) * BLOCK_SIZE, RECORD_SIZE)
        if record[:4] != MAGIC:
            raise ValueError("live factory MZKV record magic mismatch")
        checked_crc(record, 12)
        key_size, value_size = struct.unpack_from("<II", record, 4)
        if not (1 <= key_size <= 256 and 1 <= value_size <= 2048):
            raise ValueError("invalid factory MZKV record lengths")
        if record[16:16 + key_size] != key:
            continue
        value = record[VALUE_OFFSET:VALUE_OFFSET + value_size]
        # Security records have a 256-byte RSA signature encoded as hex,
        # followed by the original ASCII value. No encryption is involved.
        if (value_size != SIGNATURE_HEX_SIZE + 13
                or not re.fullmatch(rb"[0-9A-Fa-f]{524}\0", value)):
            raise ValueError("invalid factory MAC record format")
        raw = value[SIGNATURE_HEX_SIZE:-1].decode("ascii").upper()
        address = ":".join(raw[i:i + 2] for i in range(0, 12, 2))
        if not valid_address(address):
            raise ValueError("invalid factory MAC address")
        return address
    raise ValueError(f"factory {kind} address record not found")


def management(index, command):
    return subprocess.run(
        ["btmgmt", "--timeout", "2", "--index", str(index), *command],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=4,
        env={**os.environ, "LC_ALL": "C"},
    ).stdout


def reported_address(info):
    match = re.search(r"\baddr ([0-9A-Fa-f:]{17})\b", info)
    return match.group(1).upper() if match else None


def configure_bluetooth(index, address, query=management, pause=time.sleep):
    deadline = time.monotonic() + 45
    while time.monotonic() < deadline:
        info = query(index, ["info"])
        current = reported_address(info)
        if current == address:
            return
        config = query(index, ["config"])
        if current or re.search(r"missing options:[^\n]*\bpublic-address\b", config):
            if current:
                query(index, ["power", "off"])
            result = query(index, ["public-addr", address])
            if "Set Public Address complete" not in result:
                raise RuntimeError(result.strip())
            break
        pause(0.5)
    else:
        raise RuntimeError("Bluetooth controller did not become configurable")

    # MGMT queues firmware reload/HCI initialization asynchronously.
    while time.monotonic() < deadline:
        if reported_address(query(index, ["info"])) == address:
            return
        pause(0.5)
    raise RuntimeError("Bluetooth controller did not accept its factory address")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--partition", type=Path,
                        default=Path("/dev/disk/by-partlabel/mzkv"))
    parser.add_argument("--kind", choices=KEYS, default="bluetooth")
    parser.add_argument("--configure-bluetooth", action="store_true")
    args = parser.parse_args()
    if args.configure_bluetooth:
        controllers = [p for p in Path("/sys/class/bluetooth").glob("hci[0-9]*")
                       if "898000.serial" in p.resolve().parts]
        if not controllers:
            return 0
        if len(controllers) != 1 or args.kind != "bluetooth":
            raise ValueError("expected one on-board Bluetooth controller")
    with args.partition.open("rb") as source:
        address = read_factory_address(source, args.kind)
    if args.configure_bluetooth:
        index = int(controllers[0].name[3:])
        configure_bluetooth(index, address)
        print("Bluetooth: configured the address read from factory MZKV", flush=True)
    else:
        print(address)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, RuntimeError, subprocess.TimeoutExpired) as error:
        print(f"Factory address setup failed: {error}", file=sys.stderr)
        sys.exit(1)
