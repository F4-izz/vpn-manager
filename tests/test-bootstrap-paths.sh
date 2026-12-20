#!/usr/bin/env bash
set -Eeuo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
bootstrap="$root/install/bootstrap-debian12.sh"
manager="$root/scripts/account-manager.sh"

# The bootstrap destination must match the path checked and executed by the manager.
grep -Fq 'install -m 0750 "$(dirname "$0")/../scripts/lib/validate_backup.py" /usr/local/lib/vpn-manager/validate_backup.py' "$bootstrap"
grep -Fq '[[ -x /usr/local/lib/vpn-manager/validate_backup.py ]]' "$manager"
grep -Fq 'python3 /usr/local/lib/vpn-manager/validate_backup.py "$tmp"' "$manager"

echo "Bootstrap/helper path consistency checks passed."
