#!/usr/bin/env python3
"""Validate VPN Manager backup archives before extraction."""
import re
import sys
import tarfile

ALLOWED_FILES = {
    "opt/vpn-manager/config/accounts.json",
    "opt/vpn-manager/config/domain",
    "usr/local/etc/xray/config.json",
    "etc/caddy/Caddyfile",
    "etc/caddy/vpn-manager-routes.caddy",
    "etc/haproxy/haproxy.cfg",
    "etc/ssh/sshd_config.d/90-vpn-manager.conf",
}
ALLOWED_DIRS = {
    "opt", "opt/vpn-manager", "opt/vpn-manager/config",
    "usr", "usr/local", "usr/local/etc", "usr/local/etc/xray",
    "etc", "etc/caddy", "etc/haproxy", "etc/ssh",
    "etc/ssh/sshd_config.d",
}
REQUIRED_FILES = {
    "opt/vpn-manager/config/accounts.json",
    "opt/vpn-manager/config/domain",
    "usr/local/etc/xray/config.json",
    "etc/caddy/Caddyfile",
    "etc/caddy/vpn-manager-routes.caddy",
    "etc/haproxy/haproxy.cfg",
}
DOMAIN_PATH = "opt/vpn-manager/config/domain"
DOMAIN_RE = re.compile(r"^(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.)+[a-z]{2,63}$")
MAX_ENTRIES = 64
MAX_MEMBER_SIZE = 16 * 1024 * 1024
MAX_TOTAL_SIZE = 64 * 1024 * 1024

def validate(path: str) -> None:
    seen = set()
    total = 0
    domain = None
    with tarfile.open(path, "r:gz") as archive:
        members = archive.getmembers()
        if len(members) > MAX_ENTRIES:
            raise ValueError("too many archive entries")
        for member in members:
            name = member.name.rstrip("/")
            if (not name or name.startswith("/") or
                    any(part in ("", ".", "..") for part in name.split("/"))):
                raise ValueError("unsafe archive path")
            if name in seen:
                raise ValueError("duplicate archive path")
            seen.add(name)
            if member.isdir():
                if name not in ALLOWED_DIRS:
                    raise ValueError("unexpected directory: " + name)
            elif member.isfile():
                if name not in ALLOWED_FILES:
                    raise ValueError("unexpected file: " + name)
                if member.size > MAX_MEMBER_SIZE:
                    raise ValueError("archive member too large")
                total += member.size
                if name == DOMAIN_PATH:
                    stream = archive.extractfile(member)
                    if stream is None:
                        raise ValueError("domain file cannot be read")
                    domain = stream.read(256).decode("ascii").strip()
            else:
                raise ValueError("links and special archive entries are forbidden")
        if not REQUIRED_FILES.issubset(seen):
            raise ValueError("required configuration files are missing")
        if total > MAX_TOTAL_SIZE:
            raise ValueError("archive expands beyond the allowed size")
        if not domain or not DOMAIN_RE.fullmatch(domain):
            raise ValueError("backup domain is missing or invalid")

if __name__ == "__main__":
    try:
        if len(sys.argv) != 2:
            raise ValueError("usage: validate_backup.py ARCHIVE.tar.gz")
        validate(sys.argv[1])
    except (OSError, UnicodeDecodeError, tarfile.TarError, ValueError) as exc:
        print("Invalid backup archive: " + str(exc), file=sys.stderr)
        sys.exit(1)
