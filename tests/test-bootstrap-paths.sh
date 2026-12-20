#!/usr/bin/env bash
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
bootstrap="$root/install/bootstrap-debian12.sh"
manager="$root/scripts/account-manager.sh"

# The bootstrap destination must match the path checked and executed by the manager.
grep -Fq 'install -m 0750 "$(dirname "$0")/../scripts/lib/validate_backup.py" /usr/local/lib/vpn-manager/validate_backup.py' "$bootstrap"
grep -Fq '[[ -x /usr/local/lib/vpn-manager/validate_backup.py ]]' "$manager"
grep -Fq 'XRAY_INSTALL_COMMIT="9d3ad49a3294d4c1d042f1fb6a16360b4d1befd1"' "$bootstrap"
grep -Fq 'XRAY_CORE_VERSION="v26.11.9"' "$bootstrap"
grep -Fq 'bash "$installer" install --version "$XRAY_CORE_VERSION"' "$bootstrap"
grep -Fq 'preflight_existing_installation' "$bootstrap"
grep -Fq 'persist_domain' "$bootstrap"
if sed -n '/^validate_domain(){/,/^}/p' "$bootstrap" | grep -Fq 'config/domain'; then
  echo "FAIL: domain is persisted before DNS/package preflight completes." >&2; exit 1
fi
awk '/^main\(\)/,/^}/' "$bootstrap" | grep -Fq '  persist_domain'
grep -Fq 'is_pristine_package_haproxy_config' "$bootstrap"
grep -Fq "dpkg-query -W -f='" "$bootstrap"
grep -Fq '${Conffiles}' "$bootstrap"
grep -Fq 'existing+=("/etc/haproxy/haproxy.cfg")' "$bootstrap"
grep -Fq '/usr/share/keyrings/caddy-stable-archive-keyring.gpg' "$bootstrap"
grep -Fq 'caddy_source_disabled="${caddy_source}.bootstrap-disabled"' "$bootstrap"
grep -Fq 'mv "$caddy_source" "$caddy_source_disabled"' "$bootstrap"
grep -Fq 'rm -f "$caddy_source_disabled"' "$bootstrap"
grep -Fq 'curl -fsSL "https://github.com/XTLS/Xray-install/raw/$XRAY_INSTALL_COMMIT/install-release.sh"' "$bootstrap"
grep -Fq "jq -e 'type == \"object\" and length == 0'" "$bootstrap"
grep -Fq 'chown root:xray "$XRAY_CONFIG"' "$bootstrap"
grep -Fq 'chmod 0640 "$XRAY_CONFIG"' "$bootstrap"
grep -Fq 'install -o root -g xray -m 0640 "$dir/xray.json" "$VM_XRAY_CONFIG"' "$root/scripts/lib/connection-limits.sh"
grep -Fq 'chown root:xray "$XRAY_CONFIG" && chmod 0640 "$XRAY_CONFIG"' "$manager"

echo "Bootstrap/helper path consistency checks passed."

# A failed encryption attempt must never delete a pre-existing timestamp-colliding backup.
grep -Fq 'rm -f "$tmp"; die "Authenticated backup encryption failed; any pre-existing backup was left untouched."' "$manager"
