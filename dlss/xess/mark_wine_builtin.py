#!/usr/bin/env python3
# Copyright 2026 Sercan Firat, Nivogli. SPDX-License-Identifier: Apache-2.0
"""Stamp the 16-byte Wine builtin DLL marker at offset 0x40 in the DOS stub of
a clean-room MinGW PE DLL so Wine's WINEDLLOVERRIDES=foo=b treats it as builtin."""
import sys

MARKER = b"Wine builtin DLL\x00"

def main(path: str) -> None:
    data = bytearray(open(path, "rb").read())
    if len(data) < 0x80 or data[0:2] != b"MZ":
        raise SystemExit(f"{path}: not a PE file")
    e_lfanew = int.from_bytes(data[0x3c:0x40], "little")
    if e_lfanew < 0x40 + len(MARKER):
        raise SystemExit(f"{path}: e_lfanew {hex(e_lfanew)} too small for marker")
    data[0x40:0x40 + len(MARKER)] = MARKER
    open(path, "wb").write(data)
    print(f"stamped Wine builtin marker at 0x40 in {path}")

if __name__ == "__main__":
    main(sys.argv[1])
