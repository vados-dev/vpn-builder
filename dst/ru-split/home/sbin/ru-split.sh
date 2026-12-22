#!/usr/bin/env bash

set -euo pipefail

LAN_IF="eth0"    # интерфейс, на который приходит трафик от MikroTik — сверь: ip -br a
AWG_IF="awg31"    # туннельный интерфейс
TBL=100

CACHE=/var/lib/ru-split
mkdir -p "$CACHE"

# --- какой шлюз/dev у основного аплинка: туда же пойдёт RU-трафик ---
DEF=$(ip route show default | head -1)
case "$DEF" in
  *"dev ${AWG_IF}"*) echo "основной default смотрит в туннель — проверь топологию" >&2; exit 1 ;;
esac
GW=$(awk '{for(i=1;i<NF;i++) if($i=="via") print $(i+1); exit}' <<<"$DEF")
DEV=$(awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1); exit}' <<<"$DEF")

# --- список RU-сетей: сеть, при неудаче кеш ---
if curl -fsSL --max-time 30 \
     "https://www.ipdeny.com/ipblocks/data/aggregated/ru-aggregated.zone" \
     -o "$CACHE/ru4.zone"; then
  :
elif [ ! -s "$CACHE/ru4.zone" ]; then
  echo "нет ни сети, ни кеша" >&2; exit 1
fi
curl -fsSL --max-time 30 \
  "https://www.ipdeny.com/ipblocks/data/aggregated/ru6-aggregated.zone" \
  -o "$CACHE/ru6.zone" || true

# --- таблица 100: default в туннель, приватные диапазоны - напрямую ---
ip route flush table "$TBL"
ip route add default dev "$AWG_IF" table "$TBL"
for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
  if [ -n "$GW" ]; then
    ip route add "$net" via "$GW" dev "$DEV" table "$TBL"
  else
    ip route add "$net" dev "$DEV" table "$TBL"
  fi
done

# --- RU IPv4 и IPv6 пачкой через ip -batch ---
tr -d '\r' < "$CACHE/ru4.zone" | sed '/^$/d' | \
  awk -v gw="$GW" -v dev="$DEV" -v tbl="$TBL" \
    '{ if (gw) print "route add", $1, "via", gw, "dev", dev, "table", tbl;
       else   print "route add", $1, "dev", dev, "table", tbl }' \
  > "$CACHE/ru4.batch"
ip -force -batch "$CACHE/ru4.batch"

if [ -s "$CACHE/ru6.zone" ]; then
  tr -d '\r' < "$CACHE/ru6.zone" | sed '/^$/d' | \
    awk -v dev="$DEV" -v tbl="$TBL" \
      '{ print "route add", $1, "dev", dev, "table", tbl }' \
    > "$CACHE/ru6.batch"
  ip -6 -force -batch "$CACHE/ru6.batch"
fi

# --- одно-единственное правило: всё, что вошло с LAN, смотрит таблицу 100 ---
ip rule add iif "$LAN_IF" lookup "$TBL" priority 10000 2>/dev/null || true
ip route flush cache
