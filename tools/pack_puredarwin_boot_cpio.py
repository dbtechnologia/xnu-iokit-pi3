#!/usr/bin/env python3
# Copyright (c) 2026 dbtechnologia. SPDX-License-Identifier: NOASSERTION
"""Build and verify an optional newc initrd archive for PureDarwin experiments.

The current Raspberry Pi 3B+ disk-image boot path loads BOOTAA64.EFI and
its Kernel Collection directly from the EFI System Partition; it does not
consume this archive. Keep this utility standalone until a target boot
configuration explicitly requires a CPIO initrd.
"""

from __future__ import annotations

import argparse
import pathlib
import sys
import tempfile
from dataclasses import dataclass

MAGIC = b"070701"
TRAILER = "TRAILER!!!"
REQUIRED = {"EFI/BOOT/kernel", "EFI/BOOT/boot-args.txt"}


@dataclass(frozen=True)
class Entry:
    name: str
    data: bytes
    mode: int = 0o100644
    ino: int = 1


def align4(value: int) -> int:
    return (value + 3) & ~3


def encode_entry(entry: Entry) -> bytes:
    name = entry.name.encode("ascii") + b"\0"
    fields = (
        entry.ino, entry.mode, 0, 0, 1, 0, len(entry.data),
        0, 0, 0, 0, len(name), 0,
    )
    header = MAGIC + b"".join(f"{value:08X}".encode("ascii") for value in fields)
    return header + name


def encode_newc(entries: list[Entry]) -> bytes:
    out = bytearray()
    for entry in entries:
        out.extend(encode_entry(entry))
        out.extend(b"\0" * (align4(len(out)) - len(out)))
        out.extend(entry.data)
        out.extend(b"\0" * (align4(len(out)) - len(out)))
    trailer = Entry(TRAILER, b"", mode=0, ino=len(entries) + 1)
    out.extend(encode_entry(trailer))
    out.extend(b"\0" * (align4(len(out)) - len(out)))
    return bytes(out)


def decode_newc(blob: bytes) -> dict[str, bytes]:
    offset = 0
    files: dict[str, bytes] = {}
    trailer_seen = False

    while offset + 110 <= len(blob):
        header = blob[offset:offset + 110]
        if header[:6] != MAGIC:
            raise ValueError(f"invalid newc magic at offset {offset}")
        try:
            fields = [int(header[6 + i * 8:14 + i * 8], 16) for i in range(13)]
        except ValueError as exc:
            raise ValueError(f"invalid newc header at offset {offset}") from exc

        file_size, name_size = fields[6], fields[11]
        if name_size < 1:
            raise ValueError("empty newc filename")
        name_start = offset + 110
        name_end = name_start + name_size
        if name_end > len(blob):
            raise ValueError("truncated newc filename")
        raw_name = blob[name_start:name_end]
        if raw_name[-1:] != b"\0" or b"\0" in raw_name[:-1]:
            raise ValueError("invalid newc filename terminator")
        try:
            name = raw_name[:-1].decode("ascii")
        except UnicodeDecodeError as exc:
            raise ValueError("non-ASCII CPIO filename") from exc

        data_start = align4(name_end)
        data_end = data_start + file_size
        if data_end > len(blob):
            raise ValueError(f"truncated CPIO file data: {name}")
        data = blob[data_start:data_end]
        offset = align4(data_end)

        if name == TRAILER:
            trailer_seen = True
            break
        if name in files:
            raise ValueError(f"duplicate CPIO path: {name}")
        files[name] = data

    if not trailer_seen:
        raise ValueError("newc archive has no TRAILER!!! record")
    return files


def create_archive(kernel: pathlib.Path, boot_args: str) -> bytes:
    if not kernel.is_file():
        raise FileNotFoundError(f"Kernel Collection not found: {kernel}")
    if "\0" in boot_args:
        raise ValueError("boot arguments may not contain NUL")
    args_bytes = (boot_args.rstrip("\r\n") + "\n").encode("utf-8")
    kernel_bytes = kernel.read_bytes()
    archive = encode_newc([
        Entry("EFI/BOOT/kernel", kernel_bytes, ino=1),
        Entry("EFI/BOOT/boot-args.txt", args_bytes, ino=2),
    ])
    parsed = decode_newc(archive)
    if set(parsed) != REQUIRED:
        raise ValueError(f"unexpected CPIO members: {sorted(parsed)}")
    if parsed["EFI/BOOT/kernel"] != kernel_bytes or parsed["EFI/BOOT/boot-args.txt"] != args_bytes:
        raise ValueError("newc self-verification failed")
    return archive


def self_test() -> None:
    with tempfile.TemporaryDirectory(prefix="puredarwin-cpio-") as tmp:
        kernel = pathlib.Path(tmp) / "test.kc"
        kernel.write_bytes(b"\xcf\xfa\xed\xfePureDarwin-test-kc")
        archive = create_archive(kernel, "cpus=4 -v")
        parsed = decode_newc(archive)
        assert parsed["EFI/BOOT/kernel"] == kernel.read_bytes()
        assert parsed["EFI/BOOT/boot-args.txt"] == b"cpus=4 -v\n"
        assert set(parsed) == REQUIRED
    print("newc CPIO self-test: PASS")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kernel-collection", type=pathlib.Path)
    parser.add_argument("--boot-args", default="cpus=4 -v")
    parser.add_argument("--output", type=pathlib.Path)
    parser.add_argument("--verify", type=pathlib.Path)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()

    if args.self_test:
        self_test()
        return 0
    if args.verify:
        modules = decode_newc(args.verify.read_bytes())
        missing = REQUIRED.difference(modules)
        if missing:
            raise SystemExit("missing CPIO modules: " + ", ".join(sorted(missing)))
        print(f"verified {args.verify}: {len(modules)} modules")
        return 0
    if args.kernel_collection is None or args.output is None:
        parser.error("--kernel-collection and --output are required unless --verify/--self-test is used")

    archive = create_archive(args.kernel_collection, args.boot_args)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_bytes(archive)
    print(f"created {args.output} ({len(archive)} bytes)")
    print("modules: EFI/BOOT/kernel, EFI/BOOT/boot-args.txt")
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        raise SystemExit(1)
