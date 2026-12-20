#!/usr/bin/env bash
# VPN Manager account CLI. Designed for the companion Debian 12 bootstrap.
set -Eeuo pipefail
umask 077

BASE="/opt/vpn-manager"
DB="$BASE/config/accounts.json"
XRAY_CONFIG="/usr/local/etc/xray/config.json"
DOMAIN_FILE="$BASE/config/domain"
BIN="$(command -v xray 2>/dev/null || true)"
SSH_GROUP="vpnusers"
SSH_DROPIN="/etc/ssh/sshd_config.d/90-vpn-manager.conf"
SELF="/usr/local/sbin/vpn-manager"
LOCK="/run/lock/vpn-manager.lock"

log(){ printf '[%s] %s\n' "$(date -Is)" "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
need_root(){ [[ $EUID -eq 0 ]] || die "Run with sudo: sudo vpn-manager"; }
deps(){
  for c in jq openssl date flock tar; do command -v "$c" >/dev/null || die "Missing dependency: $c"; done
  [[ -n "$BIN" && -f "$XRAY_CONFIG" && -f "$DB" && -f "$DOMAIN_FILE" ]] || die "VPN Manager bootstrap is incomplete. Run install/bootstrap-debian12.sh first."
}
with_lock(){ exec 9>"$LOCK"; flock -n 9 || die "Another VPN Manager operation is running."; }
DOMAIN="$(cat "$DOMAIN_FILE" 2>/dev/null || true)"

valid_name(){
  [[ "$1" =~ ^[a-zA-Z][a-zA-Z0-9_-]{2,19}$ ]] || die "Username must be 3-20 characters, start with a letter, and contain only letters, digits, _ or -."
}
valid_days(){ [[ "$1" =~ ^[1-9][0-9]{0,3}$ ]] || die "Days must be an integer from 1 to 9999."; }
expiry_from_days(){ date -u -d "+$1 days" '+%Y-%m-%dT%H:%M:%SZ'; }
account_exists(){ jq -e --arg u "$1" '.accounts[]? | select(.username==$u)' "$DB" >/dev/null; }

write_db(){
  local tmp
  tmp="$(mktemp "$BASE/config/accounts.XXXXXX")"
  cat > "$tmp"
  jq -e '.accounts | type=="array"' "$tmp" >/dev/null || { rm -f "$tmp"; die "Invalid account database."; }
  chmod 600 "$tmp"
  mv "$tmp" "$DB"
}

xray_apply_stdin(){
  local tmp
  tmp="$(mktemp "${XRAY_CONFIG}.XXXXXX")"
  cat > "$tmp"
  chmod 600 "$tmp"
  "$BIN" run -test -config "$tmp" >/dev/null || { rm -f "$tmp"; die "Xray configuration validation failed; existing config kept."; }
  cp -a "$XRAY_CONFIG" "$XRAY_CONFIG.vpn-manager.bak"
  mv "$tmp" "$XRAY_CONFIG"
  if ! systemctl restart xray; then
    mv "$XRAY_CONFIG.vpn-manager.bak" "$XRAY_CONFIG"
    systemctl restart xray || true
    die "Xray restart failed; previous config restored."
  fi
  rm -f "$XRAY_CONFIG.vpn-manager.bak"
}

ssh_setup(){
  getent group "$SSH_GROUP" >/dev/null || groupadd --system "$SSH_GROUP"
  install -d -m 0755 /etc/ssh/sshd_config.d
  if [[ ! -f "$SSH_DROPIN" ]]; then
    cat > "$SSH_DROPIN" <<'EOF'
# VPN Manager forwarding-only SSH accounts.
# MaxSessions 0 disables shell/subsystem sessions while allowing TCP forwarding.
Match Group vpnusers
    PasswordAuthentication yes
    KbdInteractiveAuthentication no
    AllowTcpForwarding local
    PermitOpen any
    PermitTTY no
    X11Forwarding no
    AllowAgentForwarding no
    PermitTunnel no
    MaxSessions 0
EOF
    chmod 600 "$SSH_DROPIN"
  fi
  sshd -t || die "Invalid sshd configuration. Review $SSH_DROPIN."
  systemctl reload ssh
}

make_link(){
  local proto="$1" user="$2" secret="$3" payload
  case "$proto" in
    vmess)
      payload="$(jq -nc --arg add "$DOMAIN" --arg id "$secret" --arg ps "$user" \
        '{v:"2",ps:$ps,add:$add,port:"443",id:$id,aid:"0",net:"ws",type:"none",host:$add,path:"/vmess",tls:"tls",sni:$add}')"
      printf 'vmess://%s\n' "$(printf '%s' "$payload" | base64 -w0)"
      ;;
    vless)
      printf 'vless://%s@%s:443?encryption=none&security=tls&type=ws&host=%s&path=%%2Fvless&sni=%s#%s\n' "$secret" "$DOMAIN" "$DOMAIN" "$DOMAIN" "$user"
      ;;
    trojan)
      printf 'trojan://%s@%s:443?security=tls&type=ws&host=%s&path=%%2Ftrojan&sni=%s#%s\n' "$secret" "$DOMAIN" "$DOMAIN" "$DOMAIN" "$user"
      ;;
  esac
}

create_ssh(){
  local user="$1" days="$2" exp password
  valid_name "$user"; valid_days "$days"
  account_exists "$user" && die "Username already exists in VPN Manager."
  getent passwd "$user" >/dev/null && die "Username already exists on the operating system."
  exp="$(expiry_from_days "$days")"
  password="$(openssl rand -hex 12)"
  ssh_setup
  useradd -M -s /usr/sbin/nologin -G "$SSH_GROUP" "$user"
  printf '%s:%s\n' "$user" "$password" | chpasswd
  chage -E "$(date -u -d "$exp" '+%Y-%m-%d')" "$user"
  jq --arg u "$user" --arg exp "$exp" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '.accounts += [{protocol:"ssh",username:$u,expires_at:$exp,created_at:$now}]' "$DB" | write_db
  echo "SSH account created. Host: $DOMAIN | Port: 22"
  echo "Username: $user"
  echo "Password: $password"
  echo "Expires (UTC): $exp"
  echo "The password is shown once and is not stored in the JSON database."
}

add_xray(){
  local proto="$1" user="$2" secret="$3" tag email
  email="${proto}:${user}"
  case "$proto" in vmess) tag=vmess-ws;; vless) tag=vless-ws;; trojan) tag=trojan-ws;; esac
  case "$proto" in
    vmess)
      jq --arg t "$tag" --arg e "$email" --arg s "$secret" \
        '(.inbounds[] | select(.tag==$t) | .settings.clients) += [{"id":$s,"alterId":0,"email":$e}]' "$XRAY_CONFIG" | xray_apply_stdin
      ;;
    vless)
      jq --arg t "$tag" --arg e "$email" --arg s "$secret" \
        '(.inbounds[] | select(.tag==$t) | .settings.clients) += [{"id":$s,"email":$e}]' "$XRAY_CONFIG" | xray_apply_stdin
      ;;
    trojan)
      jq --arg t "$tag" --arg e "$email" --arg s "$secret" \
        '(.inbounds[] | select(.tag==$t) | .settings.clients) += [{"password":$s,"email":$e}]' "$XRAY_CONFIG" | xray_apply_stdin
      ;;
  esac
}

remove_xray(){
  local proto="$1" user="$2" tag email
  email="${proto}:${user}"
  case "$proto" in vmess) tag=vmess-ws;; vless) tag=vless-ws;; trojan) tag=trojan-ws;; *) return 0;; esac
  jq --arg t "$tag" --arg e "$email" \
    '(.inbounds[] | select(.tag==$t) | .settings.clients) |= map(select(.email != $e))' "$XRAY_CONFIG" | xray_apply_stdin
}

create_xray(){
  local proto="$1" user="$2" days="$3" exp secret
  valid_name "$user"; valid_days "$days"
  account_exists "$user" && die "Username already exists in VPN Manager."
  exp="$(expiry_from_days "$days")"
  case "$proto" in vmess|vless) secret="$(cat /proc/sys/kernel/random/uuid)";; trojan) secret="$(openssl rand -hex 24)";; esac
  add_xray "$proto" "$user" "$secret"
  if ! jq --arg p "$proto" --arg u "$user" --arg s "$secret" --arg exp "$exp" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    '.accounts += [{protocol:$p,username:$u,credential:$s,expires_at:$exp,created_at:$now}]' "$DB" | write_db; then
    remove_xray "$proto" "$user" || true
    die "Could not save account database; Xray client rollback attempted."
  fi
  echo "$proto account created."
  echo "Domain: $DOMAIN | Port: 443 | TLS: Caddy/Let's Encrypt"
  echo "Username: $user | Expires (UTC): $exp"
  make_link "$proto" "$user" "$secret"
}

list_accounts(){
  printf '%-9s %-20s %-22s %s\n' PROTOCOL USERNAME EXPIRES STATUS
  while IFS=$'\t' read -r proto user exp; do
    [[ -n "$user" ]] || continue
    if [[ "$(date -u -d "$exp" +%s)" -le "$(date -u +%s)" ]]; then status=EXPIRED; else status=ACTIVE; fi
    printf '%-9s %-20s %-22s %s\n' "$proto" "$user" "$exp" "$status"
  done < <(jq -r '.accounts[]? | [.protocol,.username,.expires_at] | @tsv' "$DB")
}

delete_account(){
  local user="$1" record proto
  record="$(jq -c --arg u "$user" '.accounts[]? | select(.username==$u)' "$DB" | head -n1)"
  [[ -n "$record" ]] || die "Account not found."
  proto="$(jq -r '.protocol' <<<"$record")"
  case "$proto" in
    ssh) userdel "$user" 2>/dev/null || true ;;
    vmess|vless|trojan) remove_xray "$proto" "$user" ;;
    *) die "Unknown protocol in database." ;;
  esac
  jq --arg u "$user" '.accounts |= map(select(.username!=$u))' "$DB" | write_db
  log "Deleted $proto account $user."
}

renew_account(){
  local user="$1" days="$2" record proto exp
  valid_days "$days"
  record="$(jq -c --arg u "$user" '.accounts[]? | select(.username==$u)' "$DB" | head -n1)"
  [[ -n "$record" ]] || die "Account not found."
  proto="$(jq -r '.protocol' <<<"$record")"
  exp="$(expiry_from_days "$days")"
  if [[ "$proto" == ssh ]]; then chage -E "$(date -u -d "$exp" '+%Y-%m-%d')" "$user"; fi
  jq --arg u "$user" --arg exp "$exp" '(.accounts[] | select(.username==$u) | .expires_at)=$exp' "$DB" | write_db
  log "Renewed $user until $exp UTC (counted from now)."
}

expire_accounts(){
  local record user proto exp now
  now="$(date -u +%s)"
  while IFS= read -r record; do
    [[ -n "$record" ]] || continue
    user="$(jq -r '.username' <<<"$record")"
    proto="$(jq -r '.protocol' <<<"$record")"
    exp="$(jq -r '.expires_at' <<<"$record")"
    if [[ "$(date -u -d "$exp" +%s)" -le "$now" ]]; then
      log "Expiring $proto/$user"
      delete_account "$user"
    fi
  done < <(jq -c '.accounts[]?' "$DB")
}

backup_config(){
  local stamp tmp dest
  stamp="$(date -u +%Y%m%dT%H%M%SZ)"
  install -d -m 0700 "$BASE/backup"
  tmp="$(mktemp "$BASE/backup/archive.XXXXXX.tar.gz")"
  dest="$BASE/backup/vpn-manager-$stamp.tar.gz.enc"
  local -a paths=(opt/vpn-manager/config/accounts.json usr/local/etc/xray/config.json etc/caddy/Caddyfile)
  [[ -f /etc/ssh/sshd_config.d/90-vpn-manager.conf ]] && paths+=(etc/ssh/sshd_config.d/90-vpn-manager.conf)
  tar -czf "$tmp" -C / "${paths[@]}" 2>/dev/null ||
    { rm -f "$tmp"; die "Backup failed; required files may be missing."; }
  echo "Enter a strong backup passphrase (at least 16 characters). It is not stored."
  openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -in "$tmp" -out "$dest" ||
    { rm -f "$tmp" "$dest"; die "Backup encryption failed."; }
  rm -f "$tmp"; chmod 600 "$dest"
  echo "Encrypted backup created: $dest"
}

restore_backup(){
  local file="$1" tmp listing answer
  [[ -f "$file" ]] || die "Backup file not found."
  tmp="$(mktemp "$BASE/backup/restore.XXXXXX.tar.gz")"
  openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in "$file" -out "$tmp" ||
    { rm -f "$tmp"; die "Decryption failed; wrong passphrase or damaged archive."; }
  listing="$(tar -tzf "$tmp")" || { rm -f "$tmp"; die "Invalid archive."; }
  if grep -Eq '(^/|(^|/)\.\.(/|$))' <<<"$listing"; then rm -f "$tmp"; die "Unsafe archive paths."; fi
  grep -qx 'opt/vpn-manager/config/accounts.json' <<<"$listing" || { rm -f "$tmp"; die "Accounts database missing."; }
  grep -qx 'usr/local/etc/xray/config.json' <<<"$listing" || { rm -f "$tmp"; die "Xray config missing."; }
  echo "WARNING: this replaces account database and service configuration."
  read -r -p "Type RESTORE to continue: " answer
  [[ "$answer" == RESTORE ]] || { rm -f "$tmp"; echo "Cancelled."; return; }
  tar -xzf "$tmp" -C /
  rm -f "$tmp"
  "$BIN" run -test -config "$XRAY_CONFIG" >/dev/null
  sshd -t
  systemctl restart xray caddy
  systemctl reload ssh
  echo "Restore completed. Linux SSH accounts are not recreated automatically on another VPS."
}

install_command(){
  install -m 0750 "$0" "$SELF"
  install -d -m 0700 "$BASE/logs"
  cat > /etc/cron.d/vpn-manager-expiry <<'EOF'
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
17 * * * * root /usr/local/sbin/vpn-manager expire >> /opt/vpn-manager/logs/expiry.log 2>&1
EOF
  chmod 600 /etc/cron.d/vpn-manager-expiry
  systemctl enable --now cron
  log "Installed command: sudo vpn-manager"
}

menu(){
  while true; do
    echo
    echo "========== VPN MANAGER =========="
    echo "1. Create SSH account"
    echo "2. Create VMess account"
    echo "3. Create VLESS account"
    echo "4. Create Trojan account"
    echo "5. List accounts"
    echo "6. Delete account"
    echo "7. Renew account"
    echo "8. Run expiry cleanup now"
    echo "9. Create encrypted backup"
    echo "10. Restore encrypted backup"
    echo "0. Exit"
    read -r -p "Choose: " choice
    case "$choice" in
      1) read -r -p "Username: " u; read -r -p "Days: " d; create_ssh "$u" "$d" ;;
      2|3|4) case "$choice" in 2) p=vmess;; 3) p=vless;; 4) p=trojan;; esac
        read -r -p "Username: " u; read -r -p "Days: " d; create_xray "$p" "$u" "$d" ;;
      5) list_accounts ;;
      6) read -r -p "Username: " u; delete_account "$u" ;;
      7) read -r -p "Username: " u; read -r -p "Additional days from now: " d; renew_account "$u" "$d" ;;
      8) expire_accounts ;;
      9) backup_config ;;
      10) read -r -p "Encrypted backup path: " f; restore_backup "$f" ;;
      0) exit 0 ;;
      *) echo "Invalid selection." ;;
    esac
  done
}

main(){
  need_root; deps; with_lock
  case "${1:-}" in
    install) install_command ;;
    expire) expire_accounts ;;
    restore) restore_backup "${2:-}" ;;
    *) menu ;;
  esac
}
main "$@"
