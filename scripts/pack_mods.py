#!/usr/bin/env python3
"""Encrypts MOD_CUA_TOI slots into core.dat (AES-256-GCM) and injects an obfuscated key into ContentView.swift."""

import os
import re
import struct
import sys
from pathlib import Path
from cryptography.hazmat.primitives.ciphers.aead import AESGCM


MAGIC = b"CXLO"


def parse_slot(slot_dir: Path, slot_id: int) -> bytes:
    name = f"Demo {slot_id}"
    bundle_id = ""
    container_type = "DATA"
    relative_path = ""
    auto_restore = 0.0
    mod_data = b""

    config_path = slot_dir / "cau_hinh.txt"
    if config_path.is_file():
        for raw_line in config_path.read_text(encoding="utf-8", errors="replace").splitlines():
            line = raw_line.strip()
            if not line or line.startswith("#") or "=" not in line:
                continue
            key, val = line.split("=", 1)
            key = key.strip().upper()
            val = val.strip()
            if key == "TEN" and val:
                name = val
            elif key == "BUNDLE_ID":
                bundle_id = val
            elif key == "LOAI" and val:
                container_type = val.upper()
            elif key == "DUONG_DAN":
                relative_path = val
            elif key in ("TU_KHOI_PHUC", "AUTO_RESTORE"):
                cleaned = val.lower().replace("s", "").strip()
                try:
                    sec = float(cleaned)
                    if sec > 0:
                        auto_restore = sec
                except ValueError:
                    pass

    if slot_dir.is_dir():
        for item in sorted(slot_dir.iterdir()):
            fname = item.name.lower()
            if item.is_file() and not fname.startswith(".") and fname != "cau_hinh.txt" and not fname.startswith("huong_dan"):
                mod_data = item.read_bytes()
                break

    def pack_str(s: str) -> bytes:
        b = s.encode("utf-8")
        return struct.pack("<I", len(b)) + b

    return (
        struct.pack("<I", slot_id)
        + pack_str(name)
        + pack_str(bundle_id)
        + pack_str(container_type)
        + pack_str(relative_path)
        + struct.pack("<d", auto_restore)
        + struct.pack("<I", len(mod_data))
        + mod_data
    )


def format_swift_bytes(data: bytes) -> str:
    return ", ".join(f"0x{b:02X}" for b in data)


def main() -> int:
    if len(sys.argv) != 4:
        print("Usage: pack_mods.py <MOD_CUA_TOI_dir> <out_core_dat> <ContentView.swift>")
        return 1

    mod_root = Path(sys.argv[1])
    out_dat = Path(sys.argv[2])
    content_view = Path(sys.argv[3])

    chunks = [MAGIC, struct.pack("<I", 8)]
    for i in range(1, 9):
        chunks.append(parse_slot(mod_root / f"Slot_{i}", i))
    plaintext = b"".join(chunks)

    key = os.urandom(32)
    mask = os.urandom(32)
    masked = bytes(k ^ m for k, m in zip(key, mask))
    nonce = os.urandom(12)
    ct_and_tag = AESGCM(key).encrypt(nonce, plaintext, MAGIC)

    out_dat.parent.mkdir(parents=True, exist_ok=True)
    out_dat.write_bytes(nonce + ct_and_tag)

    swift_src = content_view.read_text(encoding="utf-8")
    replacement = (
        "// BEGIN_CORE_VAULT_KEY\n"
        "private enum CoreVaultKey {\n"
        f"    static let a: [UInt8] = [{format_swift_bytes(masked)}]\n"
        f"    static let b: [UInt8] = [{format_swift_bytes(mask)}]\n"
        "}\n"
        "// END_CORE_VAULT_KEY"
    )
    updated, count = re.subn(
        r"// BEGIN_CORE_VAULT_KEY.*?// END_CORE_VAULT_KEY",
        replacement,
        swift_src,
        flags=re.DOTALL,
    )
    if count != 1:
        print("ERROR: Could not locate CoreVaultKey markers in ContentView.swift", file=sys.stderr)
        return 2

    content_view.write_text(updated, encoding="utf-8")
    print(f"Packed {len(plaintext)} bytes -> {out_dat} ({out_dat.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
