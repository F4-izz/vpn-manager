#!/usr/bin/env python3
"""Tests for authenticated backup encryption and tamper detection."""
import tempfile
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts" / "lib"))
from backup_crypto import encrypt_file, decrypt_file, MAX_ENCRYPTED

with tempfile.TemporaryDirectory() as directory:
    root = Path(directory)
    source = root / "source.tar.gz"
    encrypted = root / "backup.tar.gz.enc"
    restored = root / "restored.tar.gz"
    source.write_bytes(b"VPN Manager backup test payload\x00\x01")
    encrypt_file(source, encrypted, "correct horse battery staple")
    assert encrypted.read_bytes().startswith(b"VMBK2")
    decrypt_file(encrypted, restored, "correct horse battery staple")
    assert restored.read_bytes() == source.read_bytes()

    wrong = root / "wrong.tar.gz"
    try:
        decrypt_file(encrypted, wrong, "incorrect passphrase value")
    except ValueError:
        pass
    else:
        raise SystemExit("FAIL: wrong passphrase was accepted")

    tampered = bytearray(encrypted.read_bytes())
    tampered[len(tampered) // 2] ^= 0x01
    altered = root / "altered.tar.gz.enc"
    altered.write_bytes(tampered)
    try:
        decrypt_file(altered, root / "altered.tar.gz", "correct horse battery staple")
    except ValueError:
        pass
    else:
        raise SystemExit("FAIL: modified backup was accepted")

    oversized = root / "oversized.enc"
    with oversized.open("wb") as handle:
        handle.truncate(MAX_ENCRYPTED + 1)
    try:
        decrypt_file(oversized, root / "oversized.tar.gz", "correct horse battery staple")
    except ValueError:
        pass
    else:
        raise SystemExit("FAIL: oversized encrypted backup was accepted")

print("PASS: authenticated encryption round-trip; wrong passphrase, tampering and oversized files rejected.")
