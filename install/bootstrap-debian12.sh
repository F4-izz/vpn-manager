#!/usr/bin/env bash
# VPN Manager bootstrap for Debian 12.
# Review this script before running it. Run only on a VPS you administer.
set -Eeuo pipefail
umask 077

BASE="/opt/vpn-manager"
XRAY_CONFIG="/usr/local/etc/xray/config.json"
CADDYFILE="/etc/caddy/Caddyfile"
DOMAIN="${VPN_DOMAIN:-}"

log(){ printf '[%s] %s\n' "$(date -Is)" "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
need_root(){ [[ $EUID -eq 0 ]] || die "Run with sudo/root."; }

check_os(){
  [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release."
  . /etc/os-release
  [[ "${ID:-}" == debian && "${VERSION_ID:-}" == 12 ]] || die "This installer supports Debian 12 only."
}

validate_domain(){
  [[ -n "$DOMAIN" ]] || read -r -p "VPN domain (e.g. vpn.example.com): " DOMAIN
  DOMAIN="${DOMAIN,,}"
  [[ "$DOMAIN" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]] || die "Invalid domain name."
  install -d -m 0700 "$BASE/config"
  printf '%s\n' "$DOMAIN" > "$BASE/config/domain"
  chmod 600 "$BASE/config/domain"
}

check_dns(){
  command -v getent >/dev/null || die "getent is required."
  local ips
  ips="$(getent ahostsv4 "$DOMAIN" | awk '{print $1}' | sort -u || true)"
  [[ -n "$ips" ]] || die "DNS A record for $DOMAIN does not resolve. Point it to this VPS and retry."
  log "Resolved IPv4: $(tr '\n' ' ' <<<"$ips")"
  if getent ahostsv6 "$DOMAIN" >/dev/null 2>&1; then
    log "AAAA record detected. Ensure IPv6 reaches this VPS; remove an incorrect AAAA record."
  fi
}

install_packages(){
  export DEBIAN_FRONTEND=noninteractive
  apt-get update
  apt-get install -y ca-certificates curl gnupg debian-keyring debian-archive-keyring \
    apt-transport-https jq openssl uuid-runtime cron openssh-server tar
  install -d -m 0755 /etc/apt/keyrings
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key |
    gpg --dearmor --yes -o /etc/apt/keyrings/caddy-stable-archive-keyring.gpg
  chmod 0644 /etc/apt/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt \
    -o /etc/apt/sources.list.d/caddy-stable.list
  apt-get update
  apt-get install -y caddy

  if ! command -v xray >/dev/null 2>&1 && [[ ! -x /usr/local/bin/xray ]]; then
    log "Installing Xray using the upstream XTLS installation script."
    bash -c "$(curl -fsSL https://github.com/XTLS/Xray-install/raw/main/install-release.sh)" @ install
  fi
  [[ -x /usr/local/bin/xray ]] || command -v xray >/dev/null || die "Xray binary was not found."
  systemctl enable --now ssh cron
}

write_xray(){
  install -d -m 0755 /usr/local/etc/xray
  if [[ -e "$XRAY_CONFIG" ]]; then
    die "$XRAY_CONFIG already exists. Refusing to overwrite an existing configuration."
  fi
  cat > "$XRAY_CONFIG" <<'JSON'
{
  "log": {"loglevel": "warning"},
  "inbounds": [
    {
      "listen": "127.0.0.1", "port": 10001, "protocol": "vmess",
      "settings": {"clients": []},
      "streamSettings": {"network": "ws", "security": "none", "wsSettings": {"path": "/vmess"}},
      "tag": "vmess-ws"
    },
    {
      "listen": "127.0.0.1", "port": 10002, "protocol": "vless",
      "settings": {"clients": [], "decryption": "none"},
      "streamSettings": {"network": "ws", "security": "none", "wsSettings": {"path": "/vless"}},
      "tag": "vless-ws"
    },
    {
      "listen": "127.0.0.1", "port": 10003, "protocol": "trojan",
      "settings": {"clients": []},
      "streamSettings": {"network": "ws", "security": "none", "wsSettings": {"path": "/trojan"}},
      "tag": "trojan-ws"
    }
  ],
  "outbounds": [{"protocol": "freedom", "tag": "direct"}]
}
JSON
  chmod 600 "$XRAY_CONFIG"
  local xbin
  xbin="$(command -v xray || echo /usr/local/bin/xray)"
  "$xbin" run -test -config "$XRAY_CONFIG"
  systemctl enable xray
  systemctl restart xray
}

write_caddy(){
  install -d -m 0755 /etc/caddy
  if [[ -e "$CADDYFILE" ]]; then
    cp -a "$CADDYFILE" "$CADDYFILE.pre-vpn-manager.$(date +%s)"
  fi
  cat > "$CADDYFILE" <<EOF
$DOMAIN {
    encode zstd gzip

    @vmess path /vmess
    reverse_proxy @vmess 127.0.0.1:10001

    @vless path /vless
    reverse_proxy @vless 127.0.0.1:10002

    @trojan path /trojan
    reverse_proxy @trojan 127.0.0.1:10003

    header {
        Strict-Transport-Security "max-age=31536000"
        X-Content-Type-Options "nosniff"
        Referrer-Policy "no-referrer"
        -Server
    }
}
EOF
  caddy validate --config "$CADDYFILE" --adapter caddyfile
  systemctl enable caddy
  systemctl restart caddy
}

init_manager_dirs(){
  install -d -m 0700 "$BASE"/{config,backup,logs,generated}
  [[ -e "$BASE/config/accounts.json" ]] || printf '{"accounts":[]}\n' > "$BASE/config/accounts.json"
  chmod 600 "$BASE/config/accounts.json"
}

main(){
  need_root
  check_os
  validate_domain
  check_dns
  log "Installing dependencies and services for $DOMAIN."
  install_packages
  init_manager_dirs
  write_xray
  write_caddy
  log "Bootstrap completed. Check: curl -I https://$DOMAIN"
  log "Public inbound ports: TCP 22, 80, 443. Do not expose Xray ports 10001-10003."
}
main "$@"
