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
VM_LIMITS_LIB="/usr/local/lib/vpn-manager/connection-limits.sh"
[[ -r "$VM_LIMITS_LIB" ]] && source "$VM_LIMITS_LIB"

log(){ printf '[%s] %s\n' "$(date -Is)" "$*"; }
die(){ echo "ERROR: $*" >&2; exit 1; }
need_root(){ [[ $EUID -eq 0 ]] || die "Run with sudo: sudo vpn-manager"; }
deps(){
  for c in jq openssl date flock tar haproxy caddy ss sha256sum python3; do command -v "$c" >/dev/null || die "Missing dependency: $c"; done
  [[ -r "$VM_LIMITS_LIB" ]] || die "Connection-limit library is missing. Re-run the updated bootstrap."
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
  local proto="$1" user="$2" secret="$3" payload path encoded_path
  path="$(jq -r --arg u "$user" --arg p "$proto" '.accounts[] | select(.username==$u and .protocol==$p) | .ws_path' "$DB")"
  [[ "$path" =~ ^/c/[a-f0-9]{48}$ ]] || die "Account WebSocket path is missing or invalid."
  encoded_path="${path//\//%2F}"
  case "$proto" in
    vmess)
      payload="$(jq -nc --arg add "$DOMAIN" --arg id "$secret" --arg ps "$user" --arg path "$path" \
        '{v:"2",ps:$ps,add:$add,port:"443",id:$id,aid:"0",net:"ws",type:"none",host:$add,path:$path,tls:"tls",sni:$add}')"
      printf 'vmess://%s\n' "$(printf '%s' "$payload" | base64 -w0)"
      ;;
    vless)
      printf 'vless://%s@%s:443?encryption=none&security=tls&type=ws&host=%s&path=%s&sni=%s#%s\n' "$secret" "$DOMAIN" "$DOMAIN" "$encoded_path" "$DOMAIN" "$user"
      ;;
    trojan)
      printf 'trojan://%s@%s:443?security=tls&type=ws&host=%s&path=%s&sni=%s#%s\n' "$secret" "$DOMAIN" "$DOMAIN" "$encoded_path" "$DOMAIN" "$user"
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
  useradd -M -s /usr/sbin/nologin -G "$SSH_GROUP" "$user" || die "Could not create the operating-system account."
  if ! {
    printf '%s:%s\n' "$user" "$password" | chpasswd &&
    chage -E "$(date -u -d "$exp" '+%Y-%m-%d')" "$user" &&
    jq --arg u "$user" --arg exp "$exp" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      '.accounts += [{protocol:"ssh",username:$u,expires_at:$exp,created_at:$now}]' "$DB" | write_db
  }; then
    userdel "$user" 2>/dev/null || true
    die "SSH account setup failed; the partially created operating-system account was removed."
  fi
  echo "SSH account created. Host: $DOMAIN | Port: 22"
  echo "Username: $user"
  echo "Password: $password"
  echo "Expires (UTC): $exp"
  echo "The password is shown once and is not stored in the JSON database."
}

create_xray(){
  local proto="$1" user="$2" days="$3" limit="$4" exp secret xport pport path old_db rendered
  valid_name "$user"; valid_days "$days"; vm_validate_limit "$limit"
  account_exists "$user" && die "Username already exists in VPN Manager."
  exp="$(expiry_from_days "$days")"
  case "$proto" in vmess|vless) secret="$(cat /proc/sys/kernel/random/uuid)";; trojan) secret="$(openssl rand -hex 24)";; *) die "Unsupported protocol.";; esac
  xport="$(vm_allocate_port "$DB" xray_port "$VM_XRAY_PORT_MIN" "$VM_XRAY_PORT_MAX")"
  pport="$(vm_allocate_port "$DB" proxy_port "$VM_PROXY_PORT_MIN" "$VM_PROXY_PORT_MAX")"
  path="$(vm_new_path)"
  old_db="$(mktemp)"; cp -a "$DB" "$old_db"
  jq --arg p "$proto" --arg u "$user" --arg s "$secret" --arg exp "$exp" --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg path "$path" --argjson xp "$xport" --argjson pp "$pport" --argjson lim "$limit" \
    '.accounts += [{protocol:$p,username:$u,credential:$s,expires_at:$exp,created_at:$now,ws_path:$path,xray_port:$xp,proxy_port:$pp,connection_limit:$lim}]' "$DB" | write_db
  if ! rendered="$(vm_render_configs)"; then cp -a "$old_db" "$DB"; rm -f "$old_db"; die "Could not render account configuration; database restored."; fi
  if ! vm_validate_configs "$rendered" || ! vm_apply_rendered_configs "$rendered"; then
    cp -a "$old_db" "$DB"; rm -rf "$rendered" "$old_db"
    die "Account provisioning failed; account database restored. Check service logs."
  fi
  rm -rf "$rendered" "$old_db"
  echo "$proto account created."
  echo "Domain: $DOMAIN | Port: 443 | TLS: Caddy/Let's Encrypt"
  echo "Username: $user | Connection limit: $limit | Expires (UTC): $exp"
  make_link "$proto" "$user" "$secret"
}

list_accounts(){
  printf '%-9s %-20s %-8s %-22s %s\n' PROTOCOL USERNAME LIMIT EXPIRES STATUS
  while IFS=$'\t' read -r proto user exp; do
    [[ -n "$user" ]] || continue
    if [[ "$(date -u -d "$exp" +%s)" -le "$(date -u +%s)" ]]; then status=EXPIRED; else status=ACTIVE; fi
    limit="$(jq -r --arg u "$user" '.accounts[] | select(.username==$u) | (.connection_limit // "-")' "$DB")"; printf '%-9s %-20s %-8s %-22s %s\n' "$proto" "$user" "$limit" "$exp" "$status"
  done < <(jq -r '.accounts[]? | [.protocol,.username,.expires_at] | @tsv' "$DB")
}

delete_account(){
  local user="$1" record proto old_db rendered
  record="$(jq -c --arg u "$user" '.accounts[]? | select(.username==$u)' "$DB" | head -n1)"
  [[ -n "$record" ]] || die "Account not found."
  proto="$(jq -r '.protocol' <<<"$record")"
  if [[ "$proto" == ssh ]]; then
    old_db="$(mktemp)"; cp -a "$DB" "$old_db"
    jq --arg u "$user" '.accounts |= map(select(.username!=$u))' "$DB" | write_db
    if ! userdel "$user"; then
      cp -a "$old_db" "$DB"; rm -f "$old_db"
      die "Could not remove Linux SSH account; database entry was restored."
    fi
    rm -f "$old_db"
  elif [[ "$proto" == vmess || "$proto" == vless || "$proto" == trojan ]]; then
    old_db="$(mktemp)"; cp -a "$DB" "$old_db"
    jq --arg u "$user" '.accounts |= map(select(.username!=$u))' "$DB" | write_db
    if ! rendered="$(vm_render_configs)"; then cp -a "$old_db" "$DB"; rm -f "$old_db"; die "Could not render account configuration; database restored."; fi
    if ! vm_validate_configs "$rendered" || ! vm_apply_rendered_configs "$rendered"; then
      cp -a "$old_db" "$DB"; rm -rf "$rendered" "$old_db"
      die "Delete failed; database restored. Check service logs."
    fi
    rm -rf "$rendered" "$old_db"
  else
    die "Unknown protocol in database."
  fi
  log "Deleted $proto account $user."
}

renew_account(){
  local user="$1" days="$2" record proto exp
  valid_days "$days"
  record="$(jq -c --arg u "$user" '.accounts[]? | select(.username==$u)' "$DB" | head -n1)"
  [[ -n "$record" ]] || die "Account not found."
  proto="$(jq -r '.protocol' <<<"$record")"
  exp="$(expiry_from_days "$days")"
  local old_db
  old_db="$(mktemp)"; cp -a "$DB" "$old_db"
  jq --arg u "$user" --arg exp "$exp" '(.accounts[] | select(.username==$u) | .expires_at)=$exp' "$DB" | write_db
  if [[ "$proto" == ssh ]] && ! chage -E "$(date -u -d "$exp" '+%Y-%m-%d')" "$user"; then
    cp -a "$old_db" "$DB"; rm -f "$old_db"
    die "Could not update Linux SSH expiry; database change was rolled back."
  fi
  rm -f "$old_db"
  log "Renewed $user until $exp UTC (counted from now)."
}

set_connection_limit(){
  local user="$1" limit="$2" record old_db rendered proto
  vm_validate_limit "$limit"
  record="$(jq -c --arg u "$user" '.accounts[]? | select(.username==$u)' "$DB" | head -n1)"
  [[ -n "$record" ]] || die "Account not found."
  proto="$(jq -r '.protocol' <<<"$record")"
  [[ "$proto" == vmess || "$proto" == vless || "$proto" == trojan ]] || die "Connection limits apply only to Xray accounts."
  old_db="$(mktemp)"; cp -a "$DB" "$old_db"
  jq --arg u "$user" --argjson lim "$limit" '(.accounts[] | select(.username==$u) | .connection_limit)=$lim' "$DB" | write_db
  if ! rendered="$(vm_render_configs)"; then cp -a "$old_db" "$DB"; rm -f "$old_db"; die "Could not render account configuration; database restored."; fi
  if ! vm_validate_configs "$rendered" || ! vm_apply_rendered_configs "$rendered"; then
    cp -a "$old_db" "$DB"; rm -rf "$rendered" "$old_db"
    die "Limit update failed; database restored. Check service logs."
  fi
  rm -rf "$rendered" "$old_db"
  log "Connection limit for $user updated to $limit."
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
  local -a paths=(opt/vpn-manager/config/accounts.json opt/vpn-manager/config/domain usr/local/etc/xray/config.json etc/caddy/Caddyfile etc/caddy/vpn-manager-routes.caddy etc/haproxy/haproxy.cfg)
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
  local file="$1" tmp stage root answer domain backup_dir f rel absent_file
  [[ -f "$file" ]] || die "Backup file not found."
  install -d -m 0700 "$BASE/backup"
  tmp="$(mktemp "$BASE/backup/restore.XXXXXX.tar.gz")"
  stage="$(mktemp -d "$BASE/backup/restore-stage.XXXXXX")"
  root="$stage/root"
  install -d -m 0700 "$root"
  if ! openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -in "$file" -out "$tmp"; then
    rm -rf "$tmp" "$stage"; die "Decryption failed; wrong passphrase or damaged archive."
  fi
  # Validate archive members before extraction. Reject links and special files to
  # prevent path redirection, traversal, and extraction of unexpected content.
  if ! python3 - "$tmp" <<'PY'
import sys, tarfile
archive = sys.argv[1]
allowed_files = {
    "opt/vpn-manager/config/accounts.json",
    "opt/vpn-manager/config/domain",
    "usr/local/etc/xray/config.json",
    "etc/caddy/Caddyfile",
    "etc/caddy/vpn-manager-routes.caddy",
    "etc/haproxy/haproxy.cfg",
    "etc/ssh/sshd_config.d/90-vpn-manager.conf",
}
allowed_dirs = {
    "opt", "opt/vpn-manager", "opt/vpn-manager/config",
    "usr", "usr/local", "usr/local/etc", "usr/local/etc/xray",
    "etc", "etc/caddy", "etc/haproxy", "etc/ssh",
    "etc/ssh/sshd_config.d",
}
seen = set()
total = 0
try:
    with tarfile.open(archive, "r:gz") as tf:
        members = tf.getmembers()
        if len(members) > 64:
            raise ValueError("too many archive entries")
        for m in members:
            name = m.name.rstrip("/")
            if (not name or name.startswith("/") or
                any(part in ("", ".", "..") for part in name.split("/"))):
                raise ValueError("unsafe archive path")
            if name in seen:
                raise ValueError("duplicate archive path")
            seen.add(name)
            if m.isdir():
                if name not in allowed_dirs:
                    raise ValueError("unexpected directory: " + name)
            elif m.isfile():
                if name not in allowed_files:
                    raise ValueError("unexpected file: " + name)
                if m.size > 16 * 1024 * 1024:
                    raise ValueError("archive member too large")
                total += m.size
            else:
                raise ValueError("links and special archive entries are forbidden")
        required = {
            "opt/vpn-manager/config/accounts.json",
            "usr/local/etc/xray/config.json",
            "etc/caddy/Caddyfile",
            "etc/caddy/vpn-manager-routes.caddy",
            "etc/haproxy/haproxy.cfg",
        }
        if not required.issubset(seen):
            raise ValueError("required configuration files are missing")
        if total > 64 * 1024 * 1024:
            raise ValueError("archive expands beyond the allowed size")
except Exception as exc:
    print("Invalid backup archive: " + str(exc), file=sys.stderr)
    sys.exit(1)
PY
  then
    rm -rf "$tmp" "$stage"; die "Backup archive failed security validation."
  fi
  if ! tar --no-same-owner --no-same-permissions -xzf "$tmp" -C "$root"; then
    rm -rf "$tmp" "$stage"; die "Could not safely extract backup archive."
  fi
  rm -f "$tmp"
  [[ -s "$root/opt/vpn-manager/config/accounts.json" ]] || { rm -rf "$stage"; die "Restored database is empty."; }
  jq -e '.accounts | type=="array"' "$root/opt/vpn-manager/config/accounts.json" >/dev/null || { rm -rf "$stage"; die "Restored account database is invalid."; }
  jq -e '
    (.accounts | all(.[];
      (.protocol == "ssh" or .protocol == "vmess" or .protocol == "vless" or .protocol == "trojan") and
      (.username | type == "string" and test("^[A-Za-z][A-Za-z0-9_-]{2,19}$")) and
      (.expires_at | type == "string" and test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$")) and
      (if .protocol == "ssh" then true else
        (.credential | type == "string" and length >= 32) and
        (.ws_path | type == "string" and test("^/c/[a-f0-9]{48}$")) and
        (.xray_port | type == "number" and floor == . and . >= 11000 and . <= 11999) and
        (.proxy_port | type == "number" and floor == . and . >= 12000 and . <= 12999) and
        (.connection_limit | type == "number" and floor == . and . >= 1 and . <= 4096)
      end)
    )) and
    ([.accounts[].username] | length == (unique | length)) and
    ([.accounts[] | select(.protocol != "ssh") | .xray_port] | length == (unique | length)) and
    ([.accounts[] | select(.protocol != "ssh") | .proxy_port] | length == (unique | length)) and
    ([.accounts[] | select(.protocol != "ssh") | .ws_path] | length == (unique | length))
  ' "$root/opt/vpn-manager/config/accounts.json" >/dev/null || { rm -rf "$stage"; die "Restored account database failed schema or uniqueness validation."; }
  "$BIN" run -test -config "$root/usr/local/etc/xray/config.json" >/dev/null || { rm -rf "$stage"; die "Restored Xray configuration is invalid."; }
  [[ -s "$root/etc/haproxy/haproxy.cfg" ]] && haproxy -c -f "$root/etc/haproxy/haproxy.cfg" >/dev/null || { rm -rf "$stage"; die "Restored HAProxy configuration is missing or invalid."; }
  domain="$(cat "$root/opt/vpn-manager/config/domain" 2>/dev/null || true)"
  [[ -n "$domain" ]] || domain="$DOMAIN"
  if [[ -f "$root/etc/caddy/Caddyfile" && -f "$root/etc/caddy/vpn-manager-routes.caddy" ]]; then
    { printf '%s {\n    route {\n' "$domain"; sed 's/^/        /' "$root/etc/caddy/vpn-manager-routes.caddy"; printf '        respond "VPN Manager staging endpoint" 404\n    }\n}\n'; } > "$stage/Caddyfile"
    caddy validate --config "$stage/Caddyfile" --adapter caddyfile >/dev/null || { rm -rf "$stage"; die "Restored Caddy routes are invalid."; }
  else
    rm -rf "$stage"; die "Caddy configuration files are missing from backup."
  fi
  echo "WARNING: this replaces account database and service configuration."
  read -r -p "Type RESTORE to continue: " answer
  [[ "$answer" == RESTORE ]] || { rm -rf "$stage"; echo "Cancelled."; return; }
  backup_dir="$stage/current"
  absent_file="$stage/current-absent"
  : > "$absent_file"
  install -d -m 0700 "$backup_dir"
  local -a targets=(opt/vpn-manager/config/accounts.json opt/vpn-manager/config/domain usr/local/etc/xray/config.json etc/caddy/Caddyfile etc/caddy/vpn-manager-routes.caddy etc/haproxy/haproxy.cfg etc/ssh/sshd_config.d/90-vpn-manager.conf)
  for rel in "${targets[@]}"; do
    if [[ -e "/$rel" ]]; then mkdir -p "$backup_dir/$(dirname "$rel")"; cp -a "/$rel" "$backup_dir/$rel"; else printf "%s\\n" "$rel" >> "$absent_file"; fi
  done
  if ! cp -a "$root/." /; then
    cp -a "$backup_dir/." / 2>/dev/null || true
    while IFS= read -r rel; do [[ -n "$rel" ]] && rm -f "/$rel"; done < "$absent_file"
    rm -rf "$stage"; die "Restore copy failed; previous files were put back where possible."
  fi
  if ! "$BIN" run -test -config "$XRAY_CONFIG" >/dev/null || ! haproxy -c -f /etc/haproxy/haproxy.cfg >/dev/null || ! caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile >/dev/null || ! sshd -t || ! systemctl restart xray haproxy caddy; then
    cp -a "$backup_dir/." / 2>/dev/null || true
    while IFS= read -r rel; do [[ -n "$rel" ]] && rm -f "/$rel"; done < "$absent_file"
    systemctl restart xray haproxy caddy || true
    systemctl reload ssh || true
    rm -rf "$stage"
    die "Restore failed; previous configuration was restored where possible."
  fi
  systemctl reload ssh
  rm -rf "$stage"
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
    echo "11. Change Xray account connection limit"
    echo "0. Exit"
    read -r -p "Choose: " choice
    case "$choice" in
      1) read -r -p "Username: " u; read -r -p "Days: " d; create_ssh "$u" "$d" ;;
      2|3|4) case "$choice" in 2) p=vmess;; 3) p=vless;; 4) p=trojan;; esac
        read -r -p "Username: " u; read -r -p "Days: " d; read -r -p "Concurrent connection limit (1-4096): " lim; create_xray "$p" "$u" "$d" "$lim" ;;
      5) list_accounts ;;
      6) read -r -p "Username: " u; delete_account "$u" ;;
      7) read -r -p "Username: " u; read -r -p "Additional days from now: " d; renew_account "$u" "$d" ;;
      11) read -r -p "Xray username: " u; read -r -p "New concurrent connection limit: " lim; set_connection_limit "$u" "$lim" ;;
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
