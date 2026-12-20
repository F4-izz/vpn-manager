#!/usr/bin/env bash
# Offline renderer smoke test. Does not start or reload services.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
export VM_BASE="$TMP"
mkdir -p "$VM_BASE/config"
printf 'trial.example.test\n' > "$VM_BASE/config/domain"
cat > "$VM_BASE/config/accounts.json" <<'JSON'
{
  "accounts": [
    {
      "protocol": "vless",
      "username": "testalpha",
      "credential": "11111111-1111-4111-8111-111111111111",
      "ws_path": "/c/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
      "xray_port": 11000,
      "proxy_port": 12000,
      "connection_limit": 2
    },
    {
      "protocol": "trojan",
      "username": "testbravo",
      "credential": "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "ws_path": "/c/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
      "xray_port": 11001,
      "proxy_port": 12001,
      "connection_limit": 5
    }
  ]
}
JSON
source "$ROOT/scripts/lib/connection-limits.sh"
OUT="$(vm_render_configs)"
trap 'rm -rf "$TMP" "$OUT"' EXIT
jq -e '.inbounds | length == 2' "$OUT/xray.json" >/dev/null
jq -e '[.inbounds[].listen] | all(. == "127.0.0.1")' "$OUT/xray.json" >/dev/null
grep -q 'server xray_.*127.0.0.1:11000 maxconn 2' "$OUT/haproxy.cfg"
grep -q 'server xray_.*127.0.0.1:11001 maxconn 5' "$OUT/haproxy.cfg"
grep -q '/c/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa' "$OUT/routes.caddy"
grep -q '/c/bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb' "$OUT/routes.caddy"
# Limits outside the supported range must be rejected.
if vm_validate_limit 0 >/dev/null 2>&1; then
  echo "FAIL: zero connection limit was accepted." >&2; exit 1
fi
if vm_validate_limit 4097 >/dev/null 2>&1; then
  echo "FAIL: limit above HAProxy global maxconn was accepted." >&2; exit 1
fi
vm_validate_limit 4096
# Every generated listener must be loopback-only.
if grep -E '^[[:space:]]*bind ' "$OUT/haproxy.cfg" | grep -Ev '^[[:space:]]*bind 127\\.0\\.0\\.1:' >/dev/null; then
  echo "FAIL: a non-loopback HAProxy bind was generated." >&2; exit 1
fi
echo "PASS: per-account Xray, HAProxy maxconn, Caddy routes, and limit validation."
