#!/usr/bin/env python3
"""Authenticated VPN Manager backup encryption (VMBK2, AES-256-CBC + HMAC-SHA256)."""
import hashlib
import hmac
import os
import secrets
import subprocess
import sys
import tempfile
from getpass import getpass
from pathlib import Path

MAGIC = b"VMBK2"
SALT_LEN = 16
TAG_LEN = 32
ITERATIONS = 200_000
MAX_INPUT = 64 * 1024 * 1024
MAX_ENCRYPTED = MAX_INPUT + 1024


def _run_openssl(mode, source, destination, password, salt):
    with tempfile.NamedTemporaryFile(mode="wb", delete=False) as secret:
        os.chmod(secret.name, 0o600)
        secret.write(password.encode("utf-8"))
        secret_path = secret.name
    try:
        command = [
            "openssl", "enc", "-aes-256-cbc", "-pbkdf2",
            "-iter", str(ITERATIONS), "-md", "sha256", "-S", salt.hex(),
            "-pass", "file:" + secret_path, "-in", str(source),
            "-out", str(destination),
        ]
        if mode == "decrypt":
            command.insert(2, "-d")
        subprocess.run(command, check=True, stdout=subprocess.DEVNULL)
    finally:
        os.unlink(secret_path)


def _mac_key(password, salt):
    return hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"),
        b"VPN-Manager-VMBK2-HMAC" + salt, ITERATIONS, dklen=32
    )


def encrypt_file(source, destination, password):
    if len(password) < 16:
        raise ValueError("passphrase must contain at least 16 characters")
    if Path(source).stat().st_size > MAX_INPUT:
        raise ValueError("input archive is too large")
    salt = secrets.token_bytes(SALT_LEN)
    with tempfile.NamedTemporaryFile(delete=False) as encrypted:
        encrypted_path = encrypted.name
    try:
        _run_openssl("encrypt", source, encrypted_path, password, salt)
        ciphertext = Path(encrypted_path).read_bytes()
        header = MAGIC + salt
        tag = hmac.new(_mac_key(password, salt), header + ciphertext, hashlib.sha256).digest()
        target = Path(destination)
        target.parent.mkdir(parents=True, exist_ok=True)
        fd, staged_path = tempfile.mkstemp(prefix=".vmbk2-", dir=target.parent)
        try:
            with os.fdopen(fd, "wb") as output:
                os.fchmod(output.fileno(), 0o600)
                output.write(header + ciphertext + tag)
                output.flush()
                os.fsync(output.fileno())
            # link() publishes atomically and refuses to overwrite an existing backup.
            os.link(staged_path, target)
        finally:
            if os.path.exists(staged_path):
                os.unlink(staged_path)
    finally:
        if os.path.exists(encrypted_path):
            os.unlink(encrypted_path)


def decrypt_file(source, destination, password):
    source_path = Path(source)
    if source_path.stat().st_size > MAX_ENCRYPTED:
        raise ValueError("encrypted backup is too large")
    blob = source_path.read_bytes()
    if len(blob) < len(MAGIC) + SALT_LEN + 16 + TAG_LEN:
        raise ValueError("backup file is truncated")
    if blob[:len(MAGIC)] != MAGIC:
        raise ValueError("unsupported backup format; legacy unauthenticated backups are not accepted")
    header = blob[:len(MAGIC) + SALT_LEN]
    salt = blob[len(MAGIC):len(MAGIC) + SALT_LEN]
    ciphertext, supplied_tag = blob[len(header):-TAG_LEN], blob[-TAG_LEN:]
    expected_tag = hmac.new(_mac_key(password, salt), header + ciphertext, hashlib.sha256).digest()
    if not hmac.compare_digest(supplied_tag, expected_tag):
        raise ValueError("backup authentication failed (wrong passphrase or file modified)")
    with tempfile.NamedTemporaryFile(delete=False) as encrypted:
        encrypted.write(ciphertext)
        encrypted_path = encrypted.name
    target = Path(destination)
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, staged_path = tempfile.mkstemp(prefix=".vmbk2-restore-", dir=target.parent)
    os.close(fd)
    try:
        _run_openssl("decrypt", encrypted_path, staged_path, password, salt)
        os.chmod(staged_path, 0o600)
        with open(staged_path, "rb") as output:
            os.fsync(output.fileno())
        os.replace(staged_path, target)
    finally:
        if os.path.exists(encrypted_path):
            os.unlink(encrypted_path)
        if os.path.exists(staged_path):
            os.unlink(staged_path)


def main():
    if len(sys.argv) != 4 or sys.argv[1] not in ("encrypt", "decrypt"):
        raise SystemExit("usage: backup_crypto.py encrypt|decrypt INPUT OUTPUT")
    mode, source, destination = sys.argv[1:]
    password = getpass("Backup passphrase: ")
    if mode == "encrypt":
        confirm = getpass("Confirm passphrase: ")
        if password != confirm:
            raise SystemExit("Passphrases do not match.")
    try:
        if mode == "encrypt":
            encrypt_file(source, destination, password)
        else:
            decrypt_file(source, destination, password)
    except (OSError, ValueError, subprocess.CalledProcessError) as exc:
        raise SystemExit("Backup cryptography failed: " + str(exc))


if __name__ == "__main__":
    main()
