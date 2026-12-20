#!/usr/bin/env bash
# Per-account Xray WebSocket + HAProxy TCP connection limiter.
# Sourced by vpn-manager; requires bash, jq, openssl, xray, haproxy, caddy.
set -Eeuo pipefail

VM_BASE="${VM_BASE:-/opt/vpn-manager}"
VM_DB="${VM_DB:-$VM_BASE/config/accounts.json}"
VM_XRAY_CONFIG="${VM_XRAY_CONFIG:-/usr/local/etc/xray/config.json}"
VM_HAPROXY_CONFIG="${VM_HAPROXY_CONFIG:-/etc/haproxy/haproxy.cfg}"
VM_CADDY_ROUTES="${VM_CADDY_ROUTES:-/etc/caddy/vpn-manager-routes.caddy}"
VM_XRAY_PORT_MIN="${VM_XRAY_PORT_MIN:-11000}"
VM_XRAY_PORT_MAX="${VM_XRAY_PORT_MAX:-11999}"
VM_PROXY_PORT_MIN="${VM_PROXY_PORT_MIN:-12000}"
VM_PROXY_PORT_MAX="${VM_PROXY_PORT_MAX:-12999}"

vm_die(){ printf 'ERROR: %s\n' "$*" >&2; return 1; }
vm_account_id(){ printf '%s' "$1:$2" | sha256sum | cut -c1-12; }
vm_validate_limit(){
  if [[ ! "$1" =~ ^[1-9][0-9]{0,3}$ ]]; then
    vm_die "Connection limit must be an integer from 1 to 4096 (HAProxy global ceiling)."
    return 1
  fi
  if (( 10#$1 > 4096 )); then
    vm_die "Connection limit cannot exceed HAProxy global maxconn 4096."
    return 1
  fi
}

vm_allocate_port(){
  local db="$1" field="$2" min="$3" max="$4" port used
  for ((port=min; port<=max; port++)); do
    used="$(jq -r --arg f "$field" --argjson p "$port" '[.accounts[]? | select(.[$f] == $p)] | length' "$db")"
    if [[ "$used" == "0" ]] && ! ss -H -ltn "sport = :$port" | grep -q .; then printf '%s\n' "$port"; return 0; fi
  done
  vm_die "No free port in range $min-$max."
}

vm_new_path(){ printf '/c/%s\n' "$(openssl rand -hex 24)"; }

vm_xray_inbound_json(){
  local record="$1" proto user secret port path email tag
  proto="$(jq -r '.protocol' <<<"$record")"
  user="$(jq -r '.username' <<<"$record")"
  secret="$(jq -r '.credential' <<<"$record")"
  port="$(jq -r '.xray_port' <<<"$record")"
  path="$(jq -r '.ws_path' <<<"$record")"
  email="$proto:$user"
  tag="$(vm_account_id "$proto" "$user")"
  case "$proto" in
    vmess)
      jq -n --arg email "$email" --arg secret "$secret" --arg path "$path" --arg tag "vm-$tag" --argjson port "$port" \
        '{listen:"127.0.0.1",port:$port,protocol:"vmess",settings:{clients:[{id:$secret,alterId:0,email:$email}]},streamSettings:{network:"ws",security:"none",wsSettings:{path:$path}},tag:$tag}'
      ;;
    vless)
      jq -n --arg email "$email" --arg secret "$secret" --arg path "$path" --arg tag "vl-$tag" --argjson port "$port" \
        '{listen:"127.0.0.1",port:$port,protocol:"vless",settings:{clients:[{id:$secret,email:$email}],decryption:"none"},streamSettings:{network:"ws",security:"none",wsSettings:{path:$path}},tag:$tag}'
      ;;
    trojan)
      jq -n --arg email "$email" --arg secret "$secret" --arg path "$path" --arg tag "tr-$tag" --argjson port "$port" \
        '{listen:"127.0.0.1",port:$port,protocol:"trojan",settings:{clients:[{password:$secret,email:$email}]},streamSettings:{network:"ws",security:"none",wsSettings:{path:$path}},tag:$tag}'
      ;;
    *) vm_die "Unsupported Xray protocol: $proto" ;;
  esac
}

vm_render_configs(){
  [[ -s "$VM_DB" ]] || vm_die "Account database missing or empty."
  jq -e '.accounts | type == "array"' "$VM_DB" >/dev/null || vm_die "Invalid account database."
  local tmp xray_tmp haproxy_tmp caddy_tmp record proto user id xport pport limit path
  tmp="$(mktemp -d)"
  xray_tmp="$tmp/xray.json"; haproxy_tmp="$tmp/haproxy.cfg"; caddy_tmp="$tmp/routes.caddy"
  printf '{"log":{"loglevel":"warning"},"inbounds":[],"outbounds":[{"protocol":"freedom","tag":"direct"}]}\n' > "$xray_tmp"
  cat > "$haproxy_tmp" <<'EOF'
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

EOF
  : > "$caddy_tmp"
  while IFS= read -r record; do
    [[ -n "$record" ]] || continue
    proto="$(jq -r '.protocol' <<<"$record")"
    user="$(jq -r '.username' <<<"$record")"
    id="$(vm_account_id "$proto" "$user")"
    xport="$(jq -r '.xray_port // empty' <<<"$record")"
    pport="$(jq -r '.proxy_port // empty' <<<"$record")"
    limit="$(jq -r '.connection_limit // empty' <<<"$record")"
    path="$(jq -r '.ws_path // empty' <<<"$record")"
    [[ "$xport" =~ ^[0-9]+$ && "$pport" =~ ^[0-9]+$ && "$limit" =~ ^[1-9][0-9]{0,3}$ && "$path" =~ ^/c/[a-f0-9]{48}$ ]] && (( 10#$limit <= 4096 )) || { rm -rf "$tmp"; vm_die "Account $user lacks valid connection-limit metadata; migrate or repair it first."; }
    vm_xray_inbound_json "$record" | jq -s '.[0]' > "$tmp/inbound.json"
    jq --slurpfile inbound "$tmp/inbound.json" '.inbounds += $inbound' "$xray_tmp" > "$tmp/xray.next"
    mv "$tmp/xray.next" "$xray_tmp"
    cat >> "$haproxy_tmp" <<EOF
frontend f_$id
    bind 127.0.0.1:$pport
    mode tcp
    default_backend b_$id

backend b_$id
    mode tcp
    server xray_$id 127.0.0.1:$xport maxconn $limit

EOF
    cat >> "$caddy_tmp" <<EOF
@vpn_$id path $path
reverse_proxy @vpn_$id 127.0.0.1:$pport

EOF
  done < <(jq -c '.accounts[]? | select(.protocol == "vmess" or .protocol == "vless" or .protocol == "trojan")' "$VM_DB")
  chmod 600 "$xray_tmp" "$haproxy_tmp" "$caddy_tmp"
  printf '%s\n' "$tmp"
}

vm_validate_configs(){
  local dir="$1" domain
  xray run -test -config "$dir/xray.json" >/dev/null || return 1
  haproxy -c -f "$dir/haproxy.cfg" >/dev/null || return 1
  domain="$(cat "$VM_BASE/config/domain")"
  { printf '%s {\n    route {\n' "$domain"; sed 's/^/        /' "$dir/routes.caddy"; printf '        respond "VPN Manager staging endpoint" 404\n    }\n}\n'; } > "$dir/Caddyfile"
  caddy validate --config "$dir/Caddyfile" --adapter caddyfile >/dev/null
}

vm_apply_rendered_configs(){
  local dir="$1" backup f b
  install -d -m 0700 "$VM_BASE/backup"
  backup="$(mktemp -d "$VM_BASE/backup/connection-limits.XXXXXX")" || return 1

  # Complete the backup before changing any live file.
  for f in "$VM_XRAY_CONFIG" "$VM_HAPROXY_CONFIG" "$VM_CADDY_ROUTES"; do
    if [[ -e "$f" ]]; then
      if ! cp -a "$f" "$backup/$(basename "$f")"; then
        rm -rf "$backup"
        vm_die "Could not back up $(basename "$f"); no live configuration was changed."
        return 1
      fi
    else
      : > "$backup/$(basename "$f").absent"
    fi
  done

  restore_previous(){
    local target saved failed=0
    for target in "$VM_XRAY_CONFIG" "$VM_HAPROXY_CONFIG" "$VM_CADDY_ROUTES"; do
      saved="$backup/$(basename "$target")"
      if [[ -f "$saved" ]]; then
        install -d -m 0755 "$(dirname "$target")" || { failed=1; continue; }
        cp -a "$saved" "$target" || failed=1
      elif [[ -f "$saved.absent" ]]; then
        rm -f "$target" || failed=1
      fi
    done
    return "$failed"
  }

  if ! install -d -m 0755 "$(dirname "$VM_XRAY_CONFIG")" "$(dirname "$VM_HAPROXY_CONFIG")" "$(dirname "$VM_CADDY_ROUTES")" ||
     ! install -o root -g xray -m 0640 "$dir/xray.json" "$VM_XRAY_CONFIG" ||
     ! install -m 0640 "$dir/haproxy.cfg" "$VM_HAPROXY_CONFIG" ||
     ! install -o root -g caddy -m 0640 "$dir/routes.caddy" "$VM_CADDY_ROUTES"; then
    if restore_previous; then
      rm -rf "$backup"
      vm_die "Could not install generated configuration; previous files were restored."
    else
      vm_die "CRITICAL: configuration install failed and rollback was incomplete; recovery files remain in $backup."
    fi
    return 1
  fi

  if ! systemctl restart xray haproxy caddy; then
    if restore_previous && systemctl restart xray haproxy caddy; then
      vm_die "Service apply failed; previous configuration and services were restored."
    else
      vm_die "CRITICAL: service apply failed and automatic rollback was incomplete; recovery files remain in $backup."
    fi
    return 1
  fi
  # Keep the uniquely named backup for administrator recovery.
}
