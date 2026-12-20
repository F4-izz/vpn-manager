#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/good.json" <<'JSON'
{"accounts":[
 {"protocol":"vless","username":"alpha1","credential":"11111111-1111-4111-8111-111111111111","expires_at":"2027-01-01T00:00:00Z","ws_path":"/c/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","xray_port":11000,"proxy_port":12000,"connection_limit":2},
 {"protocol":"ssh","username":"bravo1","expires_at":"2027-01-01T00:00:00Z"}
]}
JSON
jq -e -f "$ROOT/scripts/lib/validate-accounts.jq" "$TMP/good.json" >/dev/null
jq '.accounts[0].connection_limit=4097' "$TMP/good.json" > "$TMP/bad-limit.json"
if jq -e -f "$ROOT/scripts/lib/validate-accounts.jq" "$TMP/bad-limit.json" >/dev/null 2>&1; then
  echo "FAIL: invalid connection limit accepted." >&2; exit 1
fi
jq '.accounts[1].username="alpha1"' "$TMP/good.json" > "$TMP/duplicate.json"
if jq -e -f "$ROOT/scripts/lib/validate-accounts.jq" "$TMP/duplicate.json" >/dev/null 2>&1; then
  echo "FAIL: duplicate username accepted." >&2; exit 1
fi
echo "PASS: valid account database accepted; invalid limit and duplicate username rejected."
