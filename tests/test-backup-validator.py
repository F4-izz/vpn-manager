#!/usr/bin/env python3
"""Offline tests for the backup archive validator."""
import io
import os
import tarfile
import tempfile
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'scripts' / 'lib'))
from validate_backup import validate

FILES = {
    "opt/vpn-manager/config/accounts.json": b'{"accounts":[]}',
    "opt/vpn-manager/config/domain": b"trial.example.test\n",
    "usr/local/etc/xray/config.json": b'{"inbounds":[]}',
    "etc/caddy/Caddyfile": b"example.test {}",
    "etc/caddy/vpn-manager-routes.caddy": b"",
    "etc/haproxy/haproxy.cfg": b"global",
}


def make_archive(path, entries):
    with tarfile.open(path, "w:gz") as archive:
        for name, value in entries.items():
            info = tarfile.TarInfo(name)
            if isinstance(value, tarfile.TarInfo):
                archive.addfile(value)
            else:
                info.size = len(value)
                archive.addfile(info, io.BytesIO(value))


with tempfile.TemporaryDirectory() as directory:
    good = os.path.join(directory, "good.tar.gz")
    make_archive(good, FILES)
    validate(good)

    bad_link = os.path.join(directory, "link.tar.gz")
    link = tarfile.TarInfo("etc/caddy/escape")
    link.type = tarfile.SYMTYPE
    link.linkname = "/etc/passwd"
    make_archive(bad_link, {**FILES, "etc/caddy/escape": link})
    try:
        validate(bad_link)
    except ValueError:
        pass
    else:
        raise SystemExit("FAIL: symlink archive was accepted")

    bad_path = os.path.join(directory, "path.tar.gz")
    make_archive(bad_path, {**FILES, "../outside": b"bad"})
    try:
        validate(bad_path)
    except ValueError:
        pass
    else:
        raise SystemExit("FAIL: traversal archive was accepted")

print("PASS: valid backup accepted; symlink and traversal archives rejected.")
