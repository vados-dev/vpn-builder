#!/usr/bin/env bash

# awgctl — минимальный интерфейс управления пирами AmneziaWG
# Вся статика — в переменных ниже. Меняете под себя и забываете.
set -euo pipefail

AWG_DIR="${AWG_DIR:-/etc/amnezia/amneziawg}"
IFACE="${IFACE:-awg0}"
SRV_CONF="${SRV_CONF:-$AWG_DIR/$IFACE.conf}"
SRV_PUB="${SRV_PUB:-$AWG_DIR/server.pub}"      # публичный ключ сервера (одна строка)
CLIENT_DIR="$AWG_DIR/clients"
DB="$AWG_DIR/peers.db"                          # имя\tpub\tip\tpsk\tдата
CLIENT_DNS="${CLIENT_DNS:-10.9.0.1}"
CLIENT_ENDPOINT="${CLIENT_ENDPOINT:-89.110.101.17:51820}"

die() { echo "awgctl: $*" >&2; exit 1; }
have() { command -v "$1" >/dev/null 2>&1; }
TAB=$(printf '\t')

# параметры обфускации — копия из серверного [Interface]: что в конфиге, то и в клиентах
iface_params() {
  awk '/^\[Interface\]/{f=1;next} /^\[/{f=0} f && /=/' "$SRV_CONF" \
    | grep -Ev '^(PrivateKey|Address|ListenPort|MTU|Table|DNS|PostUp|PostDown|PreUp|PreDown) *=|^Jc .*AllowedIPs' \
    || true
}

# применить конфиг без разрыва сессий живых пиров
apply() {
  local tmp; tmp=$(mktemp)
  awg-quick strip "$SRV_CONF" > "$tmp"
  awg syncconf "$IFACE" "$tmp"
  rm -f "$tmp"
}

cmd_add() {
  local name="${1:-}" ip="${2:-}" i
  [ -n "$name" ] || die "usage: awgctl add <имя> [ip]"
  [ -s "$SRV_PUB" ] || die "нет $SRV_PUB"
  mkdir -p "$CLIENT_DIR"
  if [ -z "$ip" ]; then
    for i in $(seq 2 254); do
      grep -qF "AllowedIPs = 10.9.0.$i/32" "$SRV_CONF" || { ip="10.9.0.$i"; break; }
    done
    [ -n "$ip" ] || die "адреса кончились"
  fi
  grep -qF "AllowedIPs = $ip/32" "$SRV_CONF" && die "адрес $ip занят"
  [ -f "$DB" ] && grep -q "^$name$TAB" "$DB" && die "имя '$name' занято"

  local priv pub psk
  priv=$(awg genkey); pub=$(printf '%s' "$priv" | awg pubkey); psk=$(awg genpsk)

  cat > "$CLIENT_DIR/$name.conf" <<EOF
[Interface]
PrivateKey = $priv
Address = $ip/32
DNS = $CLIENT_DNS
$(iface_params)

[Peer]
PublicKey = $(cat "$SRV_PUB")
PresharedKey = $psk
Endpoint = $CLIENT_ENDPOINT
AllowedIPs = 0.0.0.0/0, ::/0
PersistentKeepalive = 25
EOF
  chmod 600 "$CLIENT_DIR/$name.conf"

  cat >> "$SRV_CONF" <<EOF

[Peer] # $name
PublicKey = $pub
PresharedKey = $psk
AllowedIPs = $ip/32
EOF
  apply
  printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$pub" "$ip" "$psk" "$(date +%F)" >> "$DB"
  chmod 600 "$DB"

  echo "OK: $name -> $ip, конфиг: $CLIENT_DIR/$name.conf"
  have qrencode && qrencode -t ansiutf8 < "$CLIENT_DIR/$name.conf"
}

cmd_del() {
  local name="${1:-}" row pub ip tmp
  [ -n "$name" ] || die "usage: awgctl del <имя>"
  [ -f "$DB" ] && grep -q "^$name$TAB" "$DB" || die "в базе нет '$name'"
  row=$(grep "^$name$TAB" "$DB")
  pub=$(awk -F'\t' '{print $2}' <<<"$row")
  ip=$(awk -F'\t' '{print $3}' <<<"$row")

  tmp=$(mktemp)
  awk -v pub="$pub" '
    BEGIN{buf=""; inpeer=0; keep=1}
    /^\[Peer\]/ { if (inpeer && keep) printf "%s", buf; inpeer=1; buf=$0"\n"; keep=1; next }
    inpeer      { buf=buf $0"\n"; if (index($0, "PublicKey = " pub)==1) keep=0; next }
    { print }
    END{ if (inpeer && keep) printf "%s", buf }
  ' "$SRV_CONF" > "$tmp"
  cat "$tmp" > "$SRV_CONF"; rm -f "$tmp"
  apply
  sed -i "/^$name$TAB/d" "$DB"
  rm -f "$CLIENT_DIR/$name.conf"
  echo "удалено: $name ($ip)"
}

cmd_list() {
  [ -s "$DB" ] || { echo "база пуста"; return 0; }
  local now; now=$(date +%s)
  local hs; hs=$(awg show "$IFACE" latest-handshakes 2>/dev/null || true)
  while IFS=$'\t' read -r name pub ip _rest; do
    local ts="" st
    ts=$(awk -v p="$pub" '$1==p{print $2}' <<<"$hs")
    if [ -n "$ts" ] && [ "$ts" != "0" ]; then
      local age=$(( (now - ts) / 60 ))
      if [ "$age" -le 180 ]; then st="жив, hs ${age} мин назад"; else st="МОЛЧИТ ${age} мин"; fi
    else
      st="handshake ещё не было"
    fi
    printf '%-16s %-10s %s\n' "$name" "$ip" "$st"
  done < "$DB"
}

case "${1:-}" in
  add)     shift; cmd_add "$@" ;;
  del|rm)  shift; cmd_del "$@" ;;
  list|ls) cmd_list ;;
  *)       echo "awgctl — add <имя> [ip] | del <имя> | list"; exit 1 ;;
esac
