#!/usr/bin/env bash
# VPN Manager bootstrap for Debian 12.
# Review this script before running it. Run only on a VPS you administer.
set -Eeuo pipefail
umask 077

BASE="/opt/vpn-manager"
XRAY_CONFIG="/usr/local/etc/xray/config.json"
CADDYFILE="/etc/caddy/Caddyfile"
DOMAIN="${VPN_DOMAIN:-}"
XRAY_INSTALL_COMMIT="9d3ad49a3294d4c1d042f1fb6a16360b4d1befd1"
XRAY_CORE_VERSION="v26.11.9"

log(){ printf '[%s] %s\n' "$(date -Is)" "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
need_root(){ [[ $EUID -eq 0 ]] || die "Run with sudo/root."; }

check_os(){
  [[ -r /etc/os-release ]] || die "Cannot read /etc/os-release."
  . /etc/os-release
  [[ "${ID:-}" == debian && "${VERSION_ID:-}" == 12 ]] || die "This installer supports Debian 12 only."
}

is_pristine_package_haproxy_config(){
  local expected actual
  [[ -f /etc/haproxy/haproxy.cfg ]] || return 1
  expected="$(dpkg-query -W -f='${Conffiles}\\n' haproxy 2>/dev/null | awk '$1 == "/etc/haproxy/haproxy.cfg" {print $2; exit}')"
  [[ "$expected" =~ ^[[:xdigit:]]{32}$ ]] || return 1
  actual="$(md5sum /etc/haproxy/haproxy.cfg | awk '{print $1}')"
  [[ "$actual" == "$expected" ]]
}

preflight_existing_installation(){
  local existing=()
  [[ -e "$XRAY_CONFIG" ]] && existing+=("$XRAY_CONFIG")
  [[ -e "$CADDYFILE" ]] && existing+=("$CADDYFILE")
  [[ -e /etc/caddy/vpn-manager-routes.caddy ]] && existing+=("/etc/caddy/vpn-manager-routes.caddy")
  [[ -e "$BASE/config/accounts.json" ]] && existing+=("$BASE/config/accounts.json")
  [[ -e "$BASE/config/domain" ]] && existing+=("$BASE/config/domain")
  if [[ -e /etc/haproxy/haproxy.cfg ]]; then
    if is_pristine_package_haproxy_config; then
      log "Found the unchanged Debian HAProxy package default; it may be replaced by the manager configuration."
    else
      existing+=("/etc/haproxy/haproxy.cfg")
    fi
  fi
  if (( ${#existing[@]} > 0 )); then
    printf 'ERROR: Existing configuration detected; bootstrap will not overwrite it:\n' >&2
    printf '  - %s\n' "${existing[@]}" >&2
    die "Use a clean staging VPS or manually review and back up existing configuration before proceeding."
  fi
}

validate_domain(){
  [[ -n "$DOMAIN" ]] || read -r -p "VPN domain (e.g. vpn.example.com): " DOMAIN
  DOMAIN="${DOMAIN,,}"
  [[ "$DOMAIN" =~ ^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}$ ]] || die "Invalid domain name."
}

persist_domain(){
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
  local caddy_source="/etc/apt/sources.list.d/caddy-stable.list"
  local caddy_source_disabled="${caddy_source}.bootstrap-disabled"
  # A stale Caddy source can make the initial dependency update fail before
  # this script has a chance to install the matching signing key.
  if [[ -f "$caddy_source" ]]; then
    mv "$caddy_source" "$caddy_source_disabled"
  fi
  apt-get update
  apt-get install -y ca-certificates curl gnupg debian-keyring debian-archive-keyring \
    apt-transport-https jq openssl uuid-runtime cron openssh-server tar haproxy iproute2 python3
  # Install the signing key before enabling the official Cloudsmith source.
  install -d -m 0755 /usr/share/keyrings
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/gpg.key |
    gpg --dearmor --yes -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  chmod 0644 /usr/share/keyrings/caddy-stable-archive-keyring.gpg
  curl -fsSL https://dl.cloudsmith.io/public/caddy/stable/debian.deb.txt \
    -o "$caddy_source"
  rm -f "$caddy_source_disabled"
  apt-get update
  apt-get install -y caddy

  if ! command -v xray >/dev/null 2>&1 && [[ ! -x /usr/local/bin/xray ]]; then
    log "Installing Xray using a pinned upstream XTLS installer revision."
    local installer
    installer="$(mktemp)"
    if ! curl -fsSL "https://github.com/XTLS/Xray-install/raw/$XRAY_INSTALL_COMMIT/install-release.sh" -o "$installer"; then
      rm -f "$installer"
      die "Could not download the pinned Xray installer."
    fi
    if ! bash "$installer" install --version "$XRAY_CORE_VERSION"; then
      rm -f "$installer"
      die "Pinned Xray installer failed."
    fi
    rm -f "$installer"
  fi
  [[ -x /usr/local/bin/xray ]] || command -v xray >/dev/null || die "Xray binary was not found."
  systemctl enable --now ssh cron
}

write_xray(){
  install -d -m 0755 /usr/local/etc/xray
  if [[ -e "$XRAY_CONFIG" ]]; then
    # The pinned upstream installer creates an empty {} config on a fresh install.
    # Replace only that known placeholder; never overwrite a non-empty configuration.
    if ! jq -e 'type == "object" and length == 0' "$XRAY_CONFIG" >/dev/null 2>&1; then
      die "$XRAY_CONFIG contains an existing configuration. Refusing to overwrite it."
    fi
  fi
  cat > "$XRAY_CONFIG" <<'JSON'
{
  "log": {"loglevel": "warning"},
  "inbounds": [],
  "outbounds": [{"protocol": "freedom", "tag": "direct"}]
}
JSON
  chown root:xray "$XRAY_CONFIG"
  chmod 0640 "$XRAY_CONFIG"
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
  : > /etc/caddy/vpn-manager-routes.caddy
  chown root:caddy /etc/caddy/vpn-manager-routes.caddy
  chmod 0640 /etc/caddy/vpn-manager-routes.caddy
  cat > "$CADDYFILE" <<EOF
$DOMAIN {
    encode zstd gzip
    route {
        import /etc/caddy/vpn-manager-routes.caddy
        respond "VPN Manager staging endpoint" 404
    }
    header {
        Strict-Transport-Security "max-age=31536000"
        X-Content-Type-Options "nosniff"
        Referrer-Policy "no-referrer"
        -Server
    }
}
EOF
  chmod 0644 "$CADDYFILE"
  caddy validate --config "$CADDYFILE" --adapter caddyfile
  systemctl enable caddy
  systemctl restart caddy
}

init_manager_dirs(){
  install -d -m 0700 "$BASE"/{config,backup,logs,generated}
  [[ -e "$BASE/config/accounts.json" ]] || printf '{"accounts":[]}\n' > "$BASE/config/accounts.json"
  chmod 600 "$BASE/config/accounts.json"
  install -d -m 0755 /usr/local/lib/vpn-manager
  install -m 0640 "$(dirname "$0")/../scripts/lib/connection-limits.sh" /usr/local/lib/vpn-manager/connection-limits.sh
  install -m 0750 "$(dirname "$0")/../scripts/lib/validate_backup.py" /usr/local/lib/vpn-manager/validate_backup.py
  install -m 0750 "$(dirname "$0")/../scripts/lib/backup_crypto.py" /usr/local/lib/vpn-manager/backup_crypto.py
  install -m 0640 "$(dirname "$0")/../scripts/lib/validate-accounts.jq" /usr/local/lib/vpn-manager/validate-accounts.jq
  cat > /etc/haproxy/haproxy.cfg <<'HAPROXY'
global
    log /dev/log local0
    log /dev/log local1 notice
    maxconn 4096
    user haproxy
    group haproxy
    daemon

defaults
    log global
    mode tcp
    option tcplog
    timeout connect 5s
    timeout client 1h
    timeout server 1h
    timeout queue 5s

listen local_stats
    bind 127.0.0.1:19999
    mode http
    stats enable
    stats uri /
    stats refresh 10s
HAPROXY
  chmod 0640 /etc/haproxy/haproxy.cfg
  haproxy -c -f /etc/haproxy/haproxy.cfg
  systemctl enable haproxy
  systemctl restart haproxy
}

main(){
  need_root
  check_os
  preflight_existing_installation
  validate_domain
  check_dns
  log "Installing dependencies and services for $DOMAIN."
  install_packages
  persist_domain
  init_manager_dirs
  write_xray
  write_caddy
  log "Bootstrap completed. Check: curl -I https://$DOMAIN"
  log "Public inbound ports: TCP 22, 80, 443. Do not expose internal Xray ports 11000-11999 or HAProxy ports 12000-12999."
}
main "$@"
