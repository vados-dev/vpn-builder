#!/usr/bin/env bash

set -o pipefail

### Colors:
###########
_c() { [ $# == 0 ] && printf "\e[0m" || printf "$1" | sed 's/\(.\)/\1;/g;s/\([SDIUFNHT]\)/2\1/g;s/\([KRGYBMCW]\)/3\1/g;s/\([krgybmcw]\)/4\1/g;y/SDIUFNHTsdiufnhtKRGYBMCWkrgybmcw/12345789123457890123456701234567/;s/^\(.*\);$/\\e[\1m/g'; }
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cecho() { printf "$(_c "$1")%b\033[0m\n" "$2"; }; ok_color() { cecho Gs "$*"; }; err_color() { cecho Rs "$*"; }; else cecho() { printf '%b\n' "$2"; }; ok_color() { echo "$*"; }; err_color() { echo "$*"; }; fi
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cprintf() { printf "$(_c "$1")%b\033[0m" "$2"; }; else cprintf() { printf '%b' "$2"; }; fi

### Основные переменные:
########################
#-> Статические системные:
SYSCONF_DIR="/etc"
#-> Статические корневые:
VPN_DIR="${SYSCONF_DIR}/VPN"
VPN_CONFIGS="${VPN_DIR}/configs"
VPN_TOOLS="${VPN_DIR}/tools"
VPN_HELPERS="${VPN_DIR}/helpers"

#-> Dynamic vars:
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "${SELF}")"
PARENT_DIR="$(dirname "${SELF_DIR}")"

ME_SELF="${SELF##*/}"
ME_CLEAN="${ME_SELF%.*}"

me_name="${0##*/}"
PROGRAM="${me_name%.*}"
ARGS=( "$@" )

FW_RUN="firewall-cmd"

#-> Static vars:
# Выводить отладочные сообщения
dbg=1

VERSION="v0.1.0"

AUTO=0
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|Error|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

# ── Журнал ────────────────────────────────────────────────
log_to() { printf '[%s] [%s] %s\n' "$(date '+%F %T')" "$1" "${*:2}" >> "$LOG_FILE" 2>/dev/null || true; }
log_info() { log_to INFO "$@"; }
log_warn() { log_to WARN "$@"; }
log_err()  { log_to ERROR "$@"; }

log_init() {
  if ! { touch "$LOG_FILE" && chmod 600 "$LOG_FILE"; } 2>/dev/null; then
    LOG_FILE="/tmp/awg-manager.log"
    return 0
  fi
  local size
  size=$(stat -c%s "$LOG_FILE" 2>/dev/null || echo 0)
  if (( size > 5242880 )); then
    mv -f "$LOG_FILE" "${LOG_FILE}.old" 2>/dev/null || true
    : > "$LOG_FILE"
    chmod 600 "$LOG_FILE" 2>/dev/null || true
  fi
}

#-> Telegram bot vars:
TG_NOTIFY=1
TG_CONFIG="/etc/awg-bot.conf"

[ "$TG_NOTIFY" = 1 ] && source "$TG_CONFIG"

LINE='━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
hdr() { cecho sB ${LINE}; cecho sW "  $*"; cecho sB ${LINE}; }
ok_box() { cecho sG ${LINE}; cecho sW "  $*"; cecho sG ${LINE}; }
cmd() { cecho sY "[✨]#: $(printf '%q ' "$@")" >&2; }
answer_box() { cecho sY " ⚡ $*"; }
ok() { local rc="$?" m="${1:-}"; [ -z "$m" ] && m="rc=${rc}"; [ "$rc" -eq 0 ] && ok_color " √ $m" || err_color " ✘ $m"; return "$rc"; }
log()  { cecho sB " 📋 INFO: [$me_name] - $*."; }
warn() { cprintf sY " ⚡ WARN:" >&2; cprintf sW " [$me_name] - $*." >&2; printf '\n' >&2; }
err()  { cprintf R  " ⚫ ERROR:" >&2; cprintf sW " [$me_name] - $*!" >&2; printf '\n' >&2; }
die()  { cprintf sR " ❌ CRITICAL: [$me_name] - $*!" >&2; printf '\n' >&2; exit 1; }
prompt_yn() { local d="${2,,}"; [ "$d" = "y" ] && cprintf sW "$1 [Y/n]: " || cprintf sW "$1 [y/N]: "; }

#-> Агенту: tg_notify — одиночный sendMessage в чат ADMIN_ID из awg-bot.conf.
#   Молчит при отсутствии конфига/переменных? НЕТ: die — промолчать нельзя,
#   нечитаемая конфа проявится на первом же уведомлении молчанием.
tg_notify()   { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_notify: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="$*" >/dev/null; }
tg_ask()      { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_ask: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="${1:-Требуется подтверждение}" >/dev/null; die "tg_ask: ожидание ответа через getUpdates — не реализовано (заглушка)"; }

ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }
overlay_cmd() { local fork="$1"; shift; [ "$1" = "--" ] && shift; local out rc v msg; out="$("$@")"; rc=$?; RC=$rc; OUT="$out"; if [ "$fork" = "--" ]; then if [ "$rc" -eq 0 ] && [[ "$out" =~ (${DEF_OK_RE}) ]]; then v=0; msg="$out"; elif [ "$rc" -eq 0 ] && [ -z "$out" ]; then v=0; msg="успех без вывода"; elif [[ "$out" =~ (${DEF_FAIL_RE}) ]] || [ "$rc" -ne 0 ]; then v=1; msg="$out"; else [ "$dbg" -eq 1 ] && answer_box "Неожиданный вывод: ${out:-пусто}"; [ "${TG_NOTIFY:-0}" = 1 ] && tg_notify "${me_name}: неожиданный вывод: ${out:-пусто}"; v=1; msg=""; fi; [ "$v" -eq 0 ]; ok "$msg"; return "$v"; fi; [[ "$(declare -p "$fork" 2>/dev/null)" == "declare -A"* ]] || die "overlay_cmd: '$fork' — не ассоциативный массив"; local tk="${fork}[true]" fk="${fork}[false]" ak="${fork}[answer]"; local ok_re="${!tk}" fail_re="${!fk}" ans_re="${!ak}"; if [ "$rc" -eq 0 ] && [ -n "$ok_re" ] && [[ "$out" =~ ($ok_re) ]]; then v=0; elif [ -n "$fail_re" ] && [[ "$out" =~ ($fail_re) ]]; then v=1; elif [ "$rc" -ne 0 ]; then v=1; else v=2; fi; return "$v"; }
input_cmd()   { [ "$dbg" -eq 1 ] && cmd "${@:3}"; overlay_cmd "$@"; }
run_cmd()     { [ "$dbg" -eq 1 ] && cmd "$@"; "$@"; }

#-> Агенту: confirm — контракт: 0 = да, 1 = нет. НЕ exit ни при каком отказе.
#   AUTO=1 проходит насквозь; пустой Enter = дефолт; нет tty = die (здесь
#   законно: без -y и без терминала продолжать нечем). Вызывающий решает:
#   шаг — || warn "пропущен"; критичная точка — || { ...; exit 0; }.
confirm() { local a; [ "${AUTO:-0}" = "1" ] && { log "Автоподтверждение: -y"; return 0; }; [ -t 0 ] || [ -t 1 ] || die "Нет интерактивного терминала — используйте -y"; read -r -p "$(prompt_yn "${1:-Уверены?}" "${2:-n}")" a < /dev/tty || die "Поток ввода закрыт — используйте -y"; a="${a:-${2:-n}}"; case "${a,,}" in y|yes) return 0;; *) warn "Отказ: пропускаем"; return 1;; esac; }

ipv6_status() {
  local iface="$1"
  ! command -v ip -6 a show dev $iface 2>/dev/null && echo "off" || echo "on"
}


# --- IPv4: адрес, маска, подсеть ---
# Подключённая подсеть берётся напрямую из таблицы маршрутизации —
# это ровно тот вид 1.2.3.0/24, который нужен:
get_net() {
  local IFACE="$1"
  [[ -n "$IFACE" ]] 2>/dev/null || return 1
  echo $(ip -4 route show dev "$IFACE" scope link proto kernel | awk '{print $1; exit}')
}

# Адрес с префиксом (10.30.30.33/24) `get_addr eth0`, только префикс: `get_addr eth0 pref` и отдельно сам адрес: `get_addr eth0 ip`:
get_addr() {
  local IFACE="$1"
  [[ -n "$IFACE" ]] 2>/dev/null || return 1
  ADDR4=$(ip -4 -o addr show dev "$IFACE" scope global | awk '{print $4; exit}')
  if [[ "$2" == "pref" ]]; then
    echo "${ADDR4#*/}"
  elif [[ "$2" == "ip" ]]; then 
    echo "${ADDR4%/*}"
  else
    echo "$ADDR4"
  fi
}

# Тоже самое с ipv6:
get_addr6() {
  local addr
  addr=$(ip -6 -o addr show dev "$1" scope global | awk '{print $4; exit}')
  if [[ -z "$addr" ]]; then
    return 1        # нет глобального IPv6
  fi
  case "$2" in
    pref) echo "${addr#*/}" ;;
    ip)   echo "${addr%/*}" ;;
    *)    echo "$addr" ;;
  esac

}

# --- IPv6: есть ли глобальный адрес и какая подсеть ---
get_ipv6_on() {
  local IFACE="$1"
  [[ -n "$IFACE" ]] 2>/dev/null || return 1
  if net6=$(get_addr6 "$IFACE"); then
    ipv6="on"
  else
    ipv6="off"
    net6=""
  fi
}

get_zone() { echo "$($FW_RUN --get-zone-of-interface="$1" 2>/dev/null)"; }

action="$1"      # up|down
awg_if="$2"       # %i
mtu="${3:-1280}"
awg_port="$4"
warpif="$5"
table="$6"       # таблица маршрутизации (200)

# Проверка и получение параметров IPv6
get_ipv6_on "$awg_if"

awg_net="$(get_net $awg_if)"
awgz="$(get_zone $awg_if)"
awg_zone="${awgz:-external}"
[[ -z "$warp_if" ]] 2>/dev/null || warp_zone="$(get_zone $warpif)"

#echo $awg_zone
#echo $warp_zone
#exit 0

mss4=$(( mtu - 40 ))
mss6=$(( mtu - 60 ))

do_up() {
  ip rule add iif "$awg_if" lookup "$table" 2>/dev/null || true
  # Форвардинг awg_if -> туннель
  fwdirect --add ipv4 filter FORWARD 0 -i $warpif -o "$awg_if" -j ACCEPT
  # Ответный трафик
  fwdirect --add ipv4 filter FORWARD 0 -i "$warpif" -o "$awg_if" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
  # NAT
  fwdirect --add ipv4 nat POSTROUTING 0 -o "$warpif" -j MASQUERADE
  # MSS
  fwperm --add "$zone" rule family="ipv4" tcp-mss-clamp value="$mss4"

  if [[ "$ipv6" == "on" ]]; then
    fwdirect --add ipv6 filter FORWARD 0 -i "$awg_if" -o "$warpif" -j ACCEPT
    fwdirect --add ipv6 filter FORWARD 0 -i "$warpif" -o "$awg_if" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    fwdirect --add ipv6 nat POSTROUTING 0 -o "$warpif" -j MASQUERADE
    fwperm --zone="$zone" rule family="ipv6" tcp-mss-clamp value="$mss6"
  fi
}

do_down() {
  if [[ "$ipv6" == "on" ]]; then
    fwperm --remove "$zone" rule family="ipv6" tcp-mss-clamp value="$mss6"
    fwdirect --remove ipv6 nat POSTROUTING 0 -o "$warpif" -j MASQUERADE
    fwdirect --remove ipv6 filter FORWARD 0 -i "$warpif" -o "$awg_if" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
    fwdirect --remove ipv6 filter FORWARD 0 -i "$awg3if" -o "$warpif" -j ACCEPT
  fi

  FW_Rich --remove "$zone" rule family="ipv4" tcp-mss-clamp value="$mss4"
  fwdirect --remove ipv4 nat POSTROUTING 0 -o "$warpif" -j MASQUERADE
  fwdirect --remove ipv4 filter FORWARD 0 -i "$warpif" -o "$awg_if" -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
  fwdirect --remove ipv4 filter FORWARD 0 -i "$awg_if" -o "$warpif" -j ACCEPT
  ip rule del iif "$awg_if" lookup "$table" 2>/dev/null || true
}

case "$action" in
  up)   do_up ;;
  down) do_down ;;
  *) echo "Использование: actions.sh <up|down> <iface> <mtu> [net] [port] [ipv6] [table] [warpif]" >&2; exit 1 ;;
esac

#awg3_tunnel_forward() {
#  local iface="$1" table="$2" action="$" zone="tunnel-out"
#  if [[ "$action" == "up" ]]; then
#    ip rule add iif $1 lookup $2
#    fwperm --new-zone="$zone" 2>/dev/null || true
#    fwperm --zone="$zone" --add-interface=%i 2>/dev/null || true
#    fwperm --permanent --zone="$zone" --add-masquerade
#    fwdirect --add-rule ipv4 filter FORWARD 0 -i $awg_if -o %i -j ACCEPT
#    fwreload
#  else
#    firewall-cmd --permanent --direct --remove-rule ipv4 filter FORWARD 0 -i awg0 -o %i -j ACCEPT 2>/dev/null || true
#    firewall-cmd --permanent --zone="$zone" --remove-masquerade 2>/dev/null || true
#    firewall-cmd --permanent --zone="$zone" --remove-interface=%i 2>/dev/null || true
#    firewall-cmd --permanent --delete-zone="$zone" 2>/dev/null || true
#    firewall-cmd --reload
#  fi
#}

#PostUp = ip rule add iif awg0 lookup 200
#PostUp = iptables -t nat -A POSTROUTING -o %i -j MASQUERADE
#PostUp = iptables -I FORWARD -i awg0 -o %i -j ACCEPT
#PostUp = iptables -I FORWARD -i %i -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT
#PostDown = ip rule del iif awg0 lookup 200
#PostDown = iptables -t nat -D POSTROUTING -o %i -j MASQUERADE
#PostDown = iptables -D FORWARD -i awg0 -o %i -j ACCEPT
#PostDown = iptables -D FORWARD -i %i -o awg0 -m conntrack --ctstate RELATED,ESTABLISHED -j ACCEPT


# --- Открытые UDP-порты на этом интерфейсе ---
# Слушающие UDP-сокеты: либо привязаны к адресу интерфейса, либо к 0.0.0.0 (т.е. ко всем)
#OPEN_UDP4=$(ss -H -lun -4 2>/dev/null | awk -v ip="$IP4" '
#  $4 ~ /:/ {
#    split($4, a, ":"); laddr=a[1]; lport=a[length(a)]
#    if (laddr == ip || laddr == "0.0.0.0" || laddr == "*") print lport
#  }' | sort -n | uniq | paste -sd, -)
#OPEN_UDP6=$(ss -H -lun -6 2>/dev/null | awk '
#  $4 ~ /\[/ {
#    lport=$4; sub(/.*]:/, "", lport)
#    print lport
#  }' | sort -n | uniq | paste -sd, -)
#echo "SUBNET4=$SUBNET4 ADDR4=$ADDR4 IPV6_ON=$IPV6_ON UDP4=${OPEN_UDP4:-none} UDP6=${OPEN_UDP6:-none}"
