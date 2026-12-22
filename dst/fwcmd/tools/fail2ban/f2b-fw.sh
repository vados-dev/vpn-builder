#!/usr/bin/env bash

# f2b-fw.sh — мост fail2ban <-> firewalld (вариант Б: два уровня)
# short|unshort <ip>  — короткий бан / конец бана (обычные jail'ы)
# quarantine|unquarantine <ip> — карантин 30 дней (recidive)
# purge — чистка истёкших карантинов (cron)
# init — идемпотентная пересборка; status; whitelist
# 
#-> Cron:
# 17 * * * * root /etc/firewalld/tools/fail2ban/f2b-fw.sh purge >/dev/null 2>&1
#
#-> Первый запуск:
# sudo -E f2b-fw.sh whitelist   # первым пунктом предложит твой текущий IP
# sudo -E f2b-fw.sh init
# f2b-fw.sh status
#
#-> Выключение SSH на внешнем интерфейсе:
# echo 'SSH_PUBLIC=no' >> /etc/firewalld/tools/.fwcmd-env
# sudo -E f2b-fw.sh init
# !!!ВНИМАНИЕ!!! Если нет VPN туннеля до сервера, или IP не в белом списке,
# доступ по SSH к серверу пропадёт, тогда только консоль хостера!

set -euo pipefail
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

FWCMD_ENV="${FWCMD_ENV:-/etc/firewalld/tools/.fwcmd-env}"
[ -r "$FWCMD_ENV" ] && . "$FWCMD_ENV"

#-> Dynamic vars:
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "${SELF}")"
PARENT_DIR="$(dirname "${SELF_DIR}")"

ME_SELF="${SELF##*/}"
ME_CLEAN="${ME_SELF%.*}"

me_name="${0##*/}"
PROGRAM="${me_name%.*}"

F2B_DIR="/var/lib/fail2ban"
CONF_DIR="/etc/firewalld/tools/fail2ban"
SET_QUAR="fw-blacklist"
SET_SHORT="fw-shortban"
LOG_PREFIX="f2ban-BLOCKED"
BLOCKLIST="$F2B_DIR/fw-blocklist.txt"
EXPIRY="$F2B_DIR/fw-expiry.txt"
LOCK="$F2B_DIR/fw-persistence.lock"
WLIST="$F2B_DIR/fw-whitelist.txt"
WAN_STATE="$CONF_DIR/.wan-zone"
QUAR_SECONDS=$((30 * 86400))

# --- Утилиты ----------------------------------------------------------

exec_with_lock() { exec 9>"$LOCK"; flock -x 9; "$@"; exec 9>&-; }
ensure_file_600() { [[ -f "$1" ]] || : > "$1"; chmod 600 "$1"; }

fwsync() { firewall-cmd --runtime-to-permanent >/dev/null 2>&1 || true; }

inject()  { fwcmd --ipset="$1" --add-entry="$2"    >/dev/null 2>&1 || true; }
unject()  { fwcmd --ipset="$1" --remove-entry="$2" >/dev/null 2>&1 || true; }

# --- Внешняя зона -------------------------------------------------------

detect_wan_zone() {
    local wan_if zone
    wan_if="$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')"
    [[ -z "$wan_if" ]] && { err "f2b-fw: нет интерфейса с default route"; return 1; }
    zone="$(fwcmd --get-zone-of-interface="$wan_if" 2>/dev/null || true)"
    [[ -z "$zone" ]] && { err "f2b-fw: интерфейс '$wan_if' не привязан к зоне"; return 1; }
    printf '%s' "$zone"
}

sync_wan_zone() {
    local new_zone old_zone
    new_zone="$(detect_wan_zone)" || return 1
    old_zone="$(cat "$WAN_STATE" 2>/dev/null || true)"
    if [[ -n "$old_zone" && "$old_zone" != "$new_zone" ]]; then
        log "f2b-fw: внешняя зона сменилась ($old_zone -> $new_zone)"
        fwperm --zone="$old_zone" --set-target=default >/dev/null 2>&1 || true
    fi
    printf '%s' "$new_zone" > "$WAN_STATE"
    printf '%s' "$new_zone"
}

# --- Whitelist -----------------------------------------------------------


valid_ip4() {
    local ip="$1" octet
    [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
    for octet in "${BASH_REMATCH[@]:1}"; do
        (( octet <= 255 )) || return 1
    done
    return 0
}

# IP без маски -> /32. Исключение: последний октет 0 или 255 без маски —
# похоже на адрес сети, уточняем (в интерактиве спрашиваем, в скриптах — ошибка).
valid_net() {
    local net="$1" ip prefix
    ip="${net%%/*}"
    valid_ip4 "$ip" || return 1
    if [[ "$net" == */* ]]; then
        prefix="${net##*/}"
        [[ "$prefix" =~ ^[0-9]+$ && $prefix -le 32 ]] || return 1
    fi
    return 0
}

normalize_entry() {
    local net="$1" ip
    ip="${net%%/*}"
    [[ "$net" == */* ]] && { printf '%s' "$net"; return 0; }
    case "${ip##*.}" in
        0|255) return 2 ;;        # неоднозначно: сеть или хост?
        *)     printf '%s/32' "$ip"; return 0 ;;
    esac
}

get_ssh_ip() {
    local ip="${SSH_CONNECTION%% *}"
    if [[ -z "$ip" ]] || ! valid_ip4 "$ip"; then
        ip=$(who am i 2>/dev/null | awk '{print $(NF-2)}')
    fi
    valid_ip4 "$ip" && printf '%s' "$ip" || return 1
}

whitelist_add() {
    local entry out
    valid_net "$1" || { err "f2b-fw: '$1' не похож на IPv4-адрес или подсеть"; return 1; }
    normalize_entry "$1"
    case $? in
        0) out="$REPLY" ;;
        2) # 1.2.3.0 или 1.2.3.255 без маски — уточняем, если живой терминал
           if [[ -t 0 ]]; then
               read -r -n 1 -p "f2b-fw: '$1' похоже на адрес сети. Добавить как ${1}/24? [y/N] " out
               echo
               [[ "${out,,}" == y ]] || return 0
               out="$1/24"
           else
               err "f2b-fw: '$1' без маски оканчивается на 0/255 — укажи маску явно (например $1/24)"; return 1
           fi ;;
    esac
    ensure_file_600 "$WLIST"
    grep -qFx "$out" "$WLIST" && { cok "$out уже в whitelist"; return 0; }
    printf '%s\n' "$out" >> "$WLIST"
    cok "$out добавлен в whitelist"
}

whitelist_del() {
    local entry out tmp
    valid_net "$1" || { err "f2b-fw: '$1' не похож на IPv4-адрес или подсеть"; return 1; }
    normalize_entry "$1"; out="$REPLY"
    [[ -s "$WLIST" ]] || return 0
    tmp=$(mktemp -p "$F2B_DIR")
    grep -vFx "$out" "$WLIST" > "$tmp" || true
    mv "$tmp" "$WLIST"; chmod 600 "$WLIST"
    cok "$out удалён из whitelist"
}

# --- Легенда ------------------------------------------------------------

f2b_legend() {
    hdr "f2b-fw: whitelist"
    cprintf sW " форматы: "; cprintf sG "1.2.3.4"; cecho sW " — одиночный IP (сохранится как /32)"
        printf "          "; cprintf sG "1.2.3.0/24"; cecho sW " — подсеть; несколько — через пробел"
        printf "          "; cprintf sY "1.2.3.0"; cecho sW " без маски — уточню, сеть это или хост"
    cprintf sW " пункты:  "; cprintf sW "a — добавить "; cprintf sC "${my_ip:-—}"; cecho sW " (IP текущего подключения)"
        printf "          "; cecho sW "c — ввести вручную | d — удалить"
        printf "          "; cecho sW "s — применить (init идемпотентен, reload до 30 сек)"
        printf "          "; cecho sW "x — выйти без изменений"
}

f2b_whitelist() {
    local my_ip reply ip
    my_ip="$(get_ssh_ip || true)"
    hdr "Whitelist: $WLIST"
    if [[ -s "$WLIST" ]]; then nl -ba "$WLIST"; else cprintf sW "  (пусто)\n"; fi
    f2b_legend
    while true; do
        read -r -e -p "$(cprintf sY '[a|c|d|s|x]?: ')" reply
        case "$reply" in
            a) [[ -n "$my_ip" ]] && whitelist_add "$my_ip" ;;
            c) read -r -p "адрес(а): " ip; for e in $ip; do whitelist_add "$e"; done ;;
            d) read -r -p "адрес(а): " ip; for e in $ip; do whitelist_del "$e"; done ;;
            s) log "применяю (init идемпотентен, до 30 секунд)"; f2b_init; return 0 ;;
            x) log "выход без изменений"; return 0 ;;
            *) warn "не понял: a/c/d/s/x" ;;
        esac
    done
}

# --- init ---------------------------------------------------------------

ensure_ipsets() {
    mkdir -p /etc/firewalld/ipsets "$CONF_DIR" "$F2B_DIR"
    if ! fwperm --get-ipsets 2>/dev/null | grep -Fxq "$SET_QUAR"; then
        cat > "/etc/firewalld/ipsets/${SET_QUAR}.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<ipset type="hash:ip">
  <option name="family" value="inet"/>
  <option name="maxelem" value="65536"/>
</ipset>
EOF
    fi
    if ! fwperm --get-ipsets 2>/dev/null | grep -Fxq "$SET_SHORT"; then
        cat > "/etc/firewalld/ipsets/${SET_SHORT}.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<ipset type="hash:ip">
  <option name="family" value="inet"/>
  <option name="maxelem" value="65536"/>
</ipset>
EOF
    fi
}

# Чистит наши rich-правила и whitelist-правила из всех зон (идемпотентно)
cleanup_rules() {
    local z rule
    while IFS= read -r z; do
        [[ -z "$z" ]] && continue
        while IFS= read -r rule; do
            [[ "$rule" == *"$SET_QUAR"* || "$rule" == *-32000* ]] || continue
            fwperm --zone="$z" --remove-rich-rule="$rule" >/dev/null 2>&1 || true
        done < <(fwperm --zone="$z" --list-rich-rules 2>/dev/null || true)
    done < <(fwperm --get-zones 2>/dev/null || true)
}

apply_raw_hardening() {
    fwdirect --remove-rule ipv4 raw PREROUTING 0 -i lo -j ACCEPT >/dev/null 2>&1 || true
    fwdirect --remove-rule ipv4 raw PREROUTING 0 -s 127.0.0.0/8 -j ACCEPT >/dev/null 2>&1 || true
    fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG NONE -j DROP >/dev/null 2>&1 || true
    fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG FIN,SYN,RST,PSH,ACK,URG -j DROP >/dev/null 2>&1 || true
    fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN FIN,SYN -j DROP >/dev/null 2>&1 || true
    fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags SYN,RST SYN,RST -j DROP >/dev/null 2>&1 || true

    fwdirect --add-rule ipv4 raw PREROUTING 0 -i lo -j ACCEPT >/dev/null 2>&1 || true
    fwdirect --add-rule ipv4 raw PREROUTING 0 -s 127.0.0.0/8 -j ACCEPT >/dev/null 2>&1 || true
    fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG NONE -j DROP >/dev/null 2>&1 || true
    fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG FIN,SYN,RST,PSH,ACK,URG -j DROP >/dev/null 2>&1 || true
    fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN FIN,SYN -j DROP >/dev/null 2>&1 || true
    fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags SYN,RST SYN,RST -j DROP >/dev/null 2>&1 || true
}

zero_trust() {
    local wan_zone="$1" port
    fwperm --zone="$wan_zone" --set-target=DROP >/dev/null 2>&1 || true
    if [[ "${SSH_PUBLIC:-yes}" == "yes" ]]; then
        fwperm --zone="$wan_zone" --add-port="${SSH_PORT:-22}/tcp" >/dev/null 2>&1 || true
    else
        # идемпотентное выключение: убрать порт, если в прошлый раз был добавлен
        fwperm --zone="$wan_zone" --remove-port="${SSH_PORT:-22}/tcp" >/dev/null 2>&1 || true
    fi
    fwperm --zone="$wan_zone" --add-port="${SSH_PORT:-22}/tcp" >/dev/null 2>&1 || true
    if [[ -n "${ACTIVE_PORTS:-}" && "${ACTIVE_PORTS:-}" != "none" ]]; then
        for port in $(echo "$ACTIVE_PORTS" | tr ',' ' '); do
            fwperm --zone="$wan_zone" --add-port="${port}/tcp" >/dev/null 2>&1 || true
            [[ "$port" == "443" ]] && fwperm --zone="$wan_zone" --add-port="443/udp" >/dev/null 2>&1 || true
        done
    fi
    fwcmd --set-log-allow=all >/dev/null 2>&1 || true
}

# fw-blacklist должен в точности совпадать с блок-листом (наша единственная истина)
reconcile_quarantine() {
    local ip
    while IFS= read -r ip; do
        [[ -z "$ip" ]] && continue
        grep -qFx "$ip" "$BLOCKLIST" || unject "$SET_QUAR" "$ip"
    done < <(fwcmd --ipset="$SET_QUAR" --get-entries 2>/dev/null || true)
    while IFS= read -r ip; do
        [[ -z "$ip" ]] && continue
        inject "$SET_QUAR" "$ip"
    done < "$BLOCKLIST"
}

f2b_init() {
    local wan_zone wl_ip
    log "f2b init: подготовка ipset и правил"
    ensure_ipsets
    ensure_file_600 "$BLOCKLIST"; ensure_file_600 "$EXPIRY"; ensure_file_600 "$WLIST"

    wan_zone="$(sync_wan_zone)" || die "f2b-fw: не удалось определить внешнюю зону"

    cleanup_rules
    fwperm --zone="$wan_zone" --add-rich-rule="rule source ipset='$SET_QUAR' log prefix='[$LOG_PREFIX] ' level='info' drop" >/dev/null 2>&1 || true
    if [[ -s "$WLIST" ]]; then
        while IFS= read -r wl_ip; do
            [[ -z "$wl_ip" ]] && continue
            fwperm --zone="$wan_zone" --add-rich-rule="rule priority='-32000' family='ipv4' source address='$wl_ip' accept" >/dev/null 2>&1 || true
        done < "$WLIST"
    fi
    apply_raw_hardening
    zero_trust "$wan_zone"

    log "Загрузка правил в kernel (может занять до 30 секунд)..."
    fwreload >/dev/null 2>&1 || true
    reconcile_quarantine; fwsync
    command -v fail2ban-client >/dev/null 2>&1 && fail2ban-client restart >/dev/null 2>&1 || true
    log "f2b-fw: готово, внешняя зона: $wan_zone"
}

# --- Баны ----------------------------------------------------------------

do_short() {
    ensure_file_600 "$F2B_DIR/.short.lockfile" 2>/dev/null || true
    inject "$SET_SHORT" "$IP_ADDRESS"; fwsync
}

do_unshort() {
    unject "$SET_SHORT" "$IP_ADDRESS"; fwsync
}

do_quarantine() {
    local expiry tmp
    expiry=$(( $(date +%s) + QUAR_SECONDS ))
    ensure_file_600 "$BLOCKLIST"; ensure_file_600 "$EXPIRY"
    grep -qFx "$IP_ADDRESS" "$BLOCKLIST" || printf '%s\n' "$IP_ADDRESS" >> "$BLOCKLIST"
    # повторный карантин снимает старый таймер
    tmp=$(mktemp -p "$F2B_DIR")
    grep -v "^${IP_ADDRESS};" "$EXPIRY" > "$tmp" || true
    printf '%s;%s\n' "$IP_ADDRESS" "$expiry" >> "$tmp"
    mv "$tmp" "$EXPIRY"; chmod 600 "$EXPIRY"
    inject "$SET_QUAR" "$IP_ADDRESS"; fwsync
}

do_unquarantine() {
    # unban от recidive карантин НЕ снимает — только продлевает отметку
    local expiry tmp
    expiry=$(( $(date +%s) + QUAR_SECONDS ))
    ensure_file_600 "$BLOCKLIST"; ensure_file_600 "$EXPIRY"
    tmp=$(mktemp -p "$F2B_DIR")
    grep -v "^${IP_ADDRESS};" "$EXPIRY" > "$tmp" || true
    printf '%s;%s\n' "$IP_ADDRESS" "$expiry" >> "$tmp"
    mv "$tmp" "$EXPIRY"; chmod 600 "$EXPIRY"
    grep -qFx "$IP_ADDRESS" "$BLOCKLIST" || printf '%s\n' "$IP_ADDRESS" >> "$BLOCKLIST"
    inject "$SET_QUAR" "$IP_ADDRESS"; fwsync
}

purge_expired() {
    [[ -s "$EXPIRY" ]] || return 0
    local now tmp ip exp
    now=$(date +%s)
    tmp=$(mktemp -p "$F2B_DIR"); chmod 600 "$tmp"
    local expired=()
    while IFS=';' read -r ip exp || [[ -n "$ip" ]]; do
        [[ -z "$ip" || -z "$exp" ]] && continue
        if (( now >= exp )); then
            expired+=("$ip")
            unject "$SET_QUAR" "$ip"
        else
            printf '%s;%s\n' "$ip" "$exp" >> "$tmp"
        fi
    done < "$EXPIRY"
    mv "$tmp" "$EXPIRY"; chmod 600 "$EXPIRY"
    if (( ${#expired[@]} > 0 )); then
        local tmp_bl tmp_ex e
        tmp_bl=$(mktemp -p "$F2B_DIR"); tmp_ex=$(mktemp -p "$F2B_DIR")
        for e in "${expired[@]}"; do printf '%s\n' "$e" >> "$tmp_ex"; done
        grep -vFxf "$tmp_ex" "$BLOCKLIST" > "$tmp_bl" || true
        mv "$tmp_bl" "$BLOCKLIST"; chmod 600 "$BLOCKLIST"; rm -f "$tmp_ex"
        fwsync
    fi
}

status() {
    echo "карантин: $(wc -l < "$BLOCKLIST" 2>/dev/null || echo 0) IP | таймеры: $(wc -l < "$EXPIRY" 2>/dev/null || echo 0) | зона: $(cat "$WAN_STATE" 2>/dev/null || echo '?')"
}

# --- Роутер --------------------------------------------------------------

IP_ADDRESS="${2:-}"
case "${1:-}" in
    short)       [[ -n "$IP_ADDRESS" ]] || die "нужен IP"; exec_with_lock do_short ;;
    unshort)     [[ -n "$IP_ADDRESS" ]] || die "нужен IP"; exec_with_lock do_unshort ;;
    quarantine)  [[ -n "$IP_ADDRESS" ]] || die "нужен IP"; exec_with_lock purge_expired; exec_with_lock do_quarantine ;;
    unquarantine)[[-n "$IP_ADDRESS" ]] || die "нужен IP"; exec_with_lock purge_expired; exec_with_lock do_unquarantine ;;
    purge)       exec_with_lock purge_expired ;;
    init)        f2b_init ;;
    status)      status ;;
    whitelist)   f2b_whitelist ;;
    *)           die "usage: f2b-fw.sh {init|status|whitelist|short <ip>|unshort <ip>|quarantine <ip>|unquarantine <ip>|purge}" ;;
esac
exit 0
