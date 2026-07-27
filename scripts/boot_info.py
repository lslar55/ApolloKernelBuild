#!/usr/bin/env python3
"""Inspect and structurally compare Android boot image v0-v2 files."""

from __future__ import annotations

import argparse
import gzip
import hashlib
import re
import struct
import sys
import zlib
from dataclasses import dataclass
from pathlib import Path


BOOT_MAGIC = b"ANDROID!"
AVB_FOOTER_MAGIC = b"AVBf"


def align(value: int, block: int) -> int:
    return (value + block - 1) // block * block


def c_string(data: bytes) -> str:
    return data.split(b"\0", 1)[0].decode("ascii", errors="replace")


def digest(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def find_linux_version(data: bytes) -> str:
    match = re.search(rb"Linux version [\x20-\x7e]{1,300}", data)
    return match.group(0).decode("ascii", errors="replace") if match else ""


@dataclass
class BootImage:
    path: Path
    data: bytes
    header_version: int
    page_size: int
    header_size: int
    os_version_raw: int
    kernel: bytes
    ramdisk: bytes
    second: bytes
    recovery_dtbo: bytes
    dtb: bytes
    cmdline: str
    avb_footer: bool
    avb_original_image_size: int
    avb_vbmeta_offset: int
    avb_vbmeta_size: int

    @classmethod
    def read(cls, path: Path) -> "BootImage":
        data = path.read_bytes()
        if len(data) < 1660 or data[:8] != BOOT_MAGIC:
            raise ValueError(f"{path}: not an Android boot image v0-v2")

        u32 = lambda offset: struct.unpack_from("<I", data, offset)[0]
        u64 = lambda offset: struct.unpack_from("<Q", data, offset)[0]
        kernel_size = u32(8)
        ramdisk_size = u32(16)
        second_size = u32(24)
        page_size = u32(36)
        header_version = u32(40)
        os_version_raw = u32(44)
        if header_version not in (0, 1, 2):
            raise ValueError(f"{path}: unsupported boot header v{header_version}")
        if page_size < 512 or page_size & (page_size - 1):
            raise ValueError(f"{path}: invalid page size {page_size}")

        recovery_size = u32(1632) if header_version >= 1 else 0
        recovery_offset = u64(1636) if header_version >= 1 else 0
        header_size = u32(1644) if header_version >= 1 else 1632
        dtb_size = u32(1648) if header_version >= 2 else 0

        kernel_offset = page_size
        ramdisk_offset = align(kernel_offset + kernel_size, page_size)
        second_offset = align(ramdisk_offset + ramdisk_size, page_size)
        after_second = align(second_offset + second_size, page_size)
        if recovery_size:
            if recovery_offset < after_second:
                raise ValueError(f"{path}: invalid recovery_dtbo offset")
            dtb_offset = align(recovery_offset + recovery_size, page_size)
        else:
            recovery_offset = after_second
            dtb_offset = after_second

        segments = {
            "kernel": (kernel_offset, kernel_size),
            "ramdisk": (ramdisk_offset, ramdisk_size),
            "second": (second_offset, second_size),
            "recovery_dtbo": (recovery_offset, recovery_size),
            "dtb": (dtb_offset, dtb_size),
        }
        for name, (offset, size) in segments.items():
            if offset + size > len(data):
                raise ValueError(f"{path}: {name} extends past end of file")

        footer = data[-64:]
        has_avb = footer[:4] == AVB_FOOTER_MAGIC
        avb_original_size = avb_offset = avb_size = 0
        if has_avb:
            _, major, minor, avb_original_size, avb_offset, avb_size = (
                struct.unpack_from(">4sIIQQQ", footer)
            )
            if (major, minor) != (1, 0):
                raise ValueError(f"{path}: unsupported AVB footer {major}.{minor}")
            if avb_offset + avb_size > len(data) - 64:
                raise ValueError(f"{path}: AVB metadata extends past footer")

        cmdline = " ".join(
            part
            for part in (c_string(data[64:576]), c_string(data[608:1632]))
            if part
        )
        return cls(
            path=path,
            data=data,
            header_version=header_version,
            page_size=page_size,
            header_size=header_size,
            os_version_raw=os_version_raw,
            kernel=data[kernel_offset : kernel_offset + kernel_size],
            ramdisk=data[ramdisk_offset : ramdisk_offset + ramdisk_size],
            second=data[second_offset : second_offset + second_size],
            recovery_dtbo=data[
                recovery_offset : recovery_offset + recovery_size
            ],
            dtb=data[dtb_offset : dtb_offset + dtb_size],
            cmdline=cmdline,
            avb_footer=has_avb,
            avb_original_image_size=avb_original_size,
            avb_vbmeta_offset=avb_offset,
            avb_vbmeta_size=avb_size,
        )

    def ramdisk_content_hash(self) -> str:
        if self.ramdisk.startswith(b"\x1f\x8b"):
            return digest(gzip.decompress(self.ramdisk))
        return digest(self.ramdisk)

    def os_version(self) -> str:
        raw = self.os_version_raw
        return f"{(raw >> 25) & 0x7f}.{(raw >> 18) & 0x7f}.{(raw >> 11) & 0x7f}"

    def os_patch(self) -> str:
        raw = self.os_version_raw
        return f"{2000 + ((raw >> 4) & 0x7f):04d}-{raw & 0xf:02d}"

    def print_info(self) -> None:
        arm64 = len(self.kernel) >= 0x3C and self.kernel[0x38:0x3C] == b"ARMd"
        print(f"path={self.path}")
        print(f"sha256={digest(self.data)}")
        print(f"header_version={self.header_version}")
        print(f"page_size={self.page_size}")
        print(f"header_size={self.header_size}")
        print(f"os_version={self.os_version()}")
        print(f"os_patch={self.os_patch()}")
        print(f"kernel_size={len(self.kernel)}")
        print(f"kernel_sha256={digest(self.kernel)}")
        print(f"kernel_arm64_image={str(arm64).lower()}")
        print(f"kernel_version={find_linux_version(self.kernel)}")
        print(f"ramdisk_size={len(self.ramdisk)}")
        print(f"ramdisk_content_sha256={self.ramdisk_content_hash()}")
        print(f"dtb_size={len(self.dtb)}")
        print(f"dtb_sha256={digest(self.dtb)}")
        print(f"cmdline={self.cmdline}")
        print(f"avb_footer={str(self.avb_footer).lower()}")
        if self.avb_footer:
            print(f"avb_original_image_size={self.avb_original_image_size}")
            print(f"avb_vbmeta_offset={self.avb_vbmeta_offset}")
            print(f"avb_vbmeta_size={self.avb_vbmeta_size}")


def inspect_kernel(path: Path) -> int:
    data = path.read_bytes()
    if len(data) < 0x3C or data[0x38:0x3C] != b"ARMd":
        print(f"error: {path} is not an uncompressed ARM64 Image", file=sys.stderr)
        return 1
    print(f"path={path}")
    print(f"sha256={digest(data)}")
    print(f"size={len(data)}")
    print("kernel_arm64_image=true")
    print(f"kernel_version={find_linux_version(data)}")
    return 0


def compare(candidate: BootImage, reference: BootImage, kernel_path: Path | None) -> int:
    failures: list[str] = []

    def same(label: str, left: object, right: object) -> None:
        if left != right:
            failures.append(f"{label} changed")

    same("header version", candidate.header_version, reference.header_version)
    same("page size", candidate.page_size, reference.page_size)
    same("header size", candidate.header_size, reference.header_size)
    same("OS version field", candidate.os_version_raw, reference.os_version_raw)
    same("cmdline", candidate.cmdline, reference.cmdline)
    same("ramdisk content", candidate.ramdisk_content_hash(), reference.ramdisk_content_hash())
    same("second stage", digest(candidate.second), digest(reference.second))
    same("recovery_dtbo", digest(candidate.recovery_dtbo), digest(reference.recovery_dtbo))
    same("DTB", digest(candidate.dtb), digest(reference.dtb))

    if reference.avb_footer and not candidate.avb_footer:
        failures.append("AVB footer is missing")
    if len(candidate.data) > len(reference.data):
        failures.append("candidate exceeds stock boot partition image size")
    if len(candidate.kernel) < 0x3C or candidate.kernel[0x38:0x3C] != b"ARMd":
        failures.append("candidate kernel is not an uncompressed ARM64 Image")
    if kernel_path and digest(candidate.kernel) != digest(kernel_path.read_bytes()):
        failures.append("packed kernel does not match requested Image")

    if failures:
        for failure in failures:
            print(f"FAIL: {failure}", file=sys.stderr)
        return 1
    print("comparison=PASS")
    print("note=AVB layout is present; the OEM digest is not cryptographically valid after replacement")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("image", nargs="?", type=Path)
    parser.add_argument("--kernel", type=Path)
    parser.add_argument("--compare", type=Path)
    parser.add_argument("--expect-kernel", type=Path)
    args = parser.parse_args()

    if args.kernel:
        if args.image or args.compare or args.expect_kernel:
            parser.error("--kernel cannot be combined with boot image options")
        return inspect_kernel(args.kernel)
    if not args.image:
        parser.error("image is required")

    try:
        candidate = BootImage.read(args.image)
        candidate.print_info()
        if args.compare:
            reference = BootImage.read(args.compare)
            return compare(candidate, reference, args.expect_kernel)
        return 0
    except (OSError, EOFError, ValueError, gzip.BadGzipFile, zlib.error) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
