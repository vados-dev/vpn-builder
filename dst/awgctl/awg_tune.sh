#!/usr/bin/env bash

#### awg-tune — sysctl-тюнинг для AmneziaWG/WireGuard site-to-site
###########################################
#-> HELP:
#-> Использование:
#    --------------
#    "./awg-tune.sh"..................Пошагово: предпроверка → аудит управляемых
#                                       ключей → kernel.printk → sysctl-шаги
#                                       (каждый с подтверждением) → применение
#                                       → чистка legacy-конфигов → проверка
#                                       фактических значений.
#    "./awg-tune.sh 1"................AUTO=1: все шаги без вопросов, тихий прогон.
#    "./awg-tune.sh 0"................AUTO=0: обычный интерактивный режим.
#
#    Что делает (шаги, каждый можно пропустить отказом):
#     - аудит всех управляемых ключей ДО изменений (step_audit)
#     - kernel.printk — сразу после аудита, в /etc/sysctl.conf (читается
#       последним, его не перекроет ни один drop-in)
#     - форвардинг (ipv4/ipv6)
#     - conntrack: nf_conntrack_max, UDP-таймауты (NAT-маппинг живёт дольше,
#       чем пауза между хендшейками), tcp_established
#     - буферы: rmem/wmem_max, netdev_max_backlog
#     - security: syncookies, syn backlog/retries, rfc1337, icmp,
#       redirects/secure/send_redirects, source_route, sysrq
#     - BBR (шаг пропускается, если bbr нет в tcp_available_congestion_control)
#     - misc: tcp_mtu_probing, rp_filter (all/default)
#     - swap: swappiness + page-cluster; swap-раздел не трогаем (по фен-шую);
#       swap-файл создаётся ТОЛЬКО если свопа нет вообще
#     - rp_filter на живом интерфейсе (runtime, sysctl -w)
#     - NIC offloads: GRO/GSO/TSO off на EXT_IF (runtime, ethtool)
#     - применить очередь в SYSCTL_FILE и sysctl -p
#     - чистка legacy-конфигов (NN-*amneziawg*.conf): наши ключи комментируются,
#       неуправляемые остаются с предупреждением, файл удаляется только если
#       активных строк не осталось (sysctl.conf не удаляется никогда)
#     - показать фактические значения ядра после применения
#
#    LOCAL_WRITE=1 ./awg-tune.sh — дополнительно сохранить одобренную очередь
#    и kernel.printk в текущую папку (независимо от AUTO; для машин,
#    недоступных при перезагрузке).
#-> END-HELP:

set -o pipefail

### Colors:
###########
_c() { [ $# == 0 ] && printf "\e[0m" || printf "$1" | sed 's/\(.\)/\1;/g;s/\([SDIUFNHT]\)/2\1/g;s/\([KRGYBMCW]\)/3\1/g;s/\([krgybmcw]\)/4\1/g;y/SDIUFNHTsdiufnhtKRGYBMCWkrgybmcw/12345789123457890123456701234567/;s/^\(.*\);$/\\e[\1m/g'; }
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cecho() { printf "$(_c "$1")%b\033[0m\n" "$2"; }; ok_color() { cecho Gs "$*"; }; err_color() { cecho Rs "$*"; }; else cecho() { printf '%b\n' "$2"; }; ok_color() { echo "$*"; }; err_color() { echo "$*"; }; fi
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cprintf() { printf "$(_c "$1")%b\033[0m" "$2"; }; else cprintf() { printf '%b' "$2"; }; fi

#-> Dynamic vars:
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "${SELF}")"
PARENT_DIR="$(dirname "${SELF_DIR}")"

ME_SELF="${SELF##*/}"
ME_CLEAN="${ME_SELF%.*}"

me_name="${0##*/}"
PROGRAM="${me_name%.*}"
ARGS=( "$@" )

#-> Static vars:
# Выводить отладочные сообщения
dbg=1
VERSION="v0.2.1"
AUTO=0
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|Error|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

#-> Агенту: awg-tune — выдранный из amneziawg-install шаг sysctl, расширенный
#   до реального тюнинга. Оригинал писал только ip_forward/ipv6 forwarding.
#   Дополнено: conntrack (главный подозреваемый по "хендшейк живёт N минут
#   и умирает": nf_conntrack: table full, dropping packet — и туннель нем;
#   пересоздание сервера чистит таблицу вместе с машиной, поэтому «лечит»),
#   UDP-таймауты (дефолт 30 с: NAT-маппинг гибнет между хендшейками),
#   буферы, MTU probing. Контракт confirm: НИКОГДА не exit — только return;
#   решение (пропустить шаг / прервать) принимает вызывающий. AUTO=1
#   проходит все подтверждения насквозь. Одобренные шаги копят строки в
#   SYSCTL_TMP; apply инсталлирует очередь в SYSCTL_FILE и делает sysctl -p.
#   rp_filter: ядро берёт MAX(all, per-iface) — all=0 в файле НЕ переопределяет
#   rp_filter=1 на живом интерфейсе, поэтому живой правится отдельным
#   sysctl -w (шаг rpfilter_runtime), а в файл пишутся all/default для ребута.
#   net.ipv4.conf.<iface>.* в sysctl.d НЕ пишем: при загрузке интерфейса ещё нет, строка будет отброшена.
#   Мой туннель: site-to-site, сети объединяются, в интернет НЕ используется.
#   Поэтому masquerade и 0.0.0.0/0 здесь не нужны, а ip_forward — обязателен.

#-> Agent (2026-12-18 23:45) START:
# v0.2.0: объединение старых оптимизаций с текущей схемой "очереди".
# Все управляемые ключи сведены в массивы PAIRS_*; из них собирается
# MANAGED_KEYS — единый источник правды для шагов, аудита (step_audit)
# и чистки legacy-конфигов (legacy_prune).
# Философия чистки: наши ключи в чужих файлах комментируются (значение
# переносится в наш SYSCTL_FILE — см. патч в plan_key), неуправляемые
# остаются с предупреждением, файл удаляется только если активных строк
# не осталось. SYSCTL_CONF_FILE не удаляется никогда — только комментирование.
# legacy_prune запускается ТОЛЬКО после успешного apply: иначе ключи
# оказались бы закомментированы в старых файлах, а в новом не записаны.
# step_printk живёт вне единого файла: /etc/sysctl.conf применяется последним
# и его не перекроет ни один drop-in — printk в нём непобеждаем.
# LOCAL_WRITE=1 — копия одобренной очереди + printk в текущую папку,
# независимо от AUTO (для машин, недоступных при перезагрузке).
#step_old awg_optimize_sysctl_ip_tcpip / _ip_tcp / _minimal — влиты в
# step_forwarding / step_security / step_bbr / step_misc (DISABLE_IPV6
# покрывает ветку minimal). NF_CONNTRACK_MAX=65536 из старого НЕ перенесён —
# сейчас CT_MAX=262144.
#optimize_swap — влита в step_swap с учётом swap-раздела: если своп уже есть
# (тем более partition) — ничего не создаём, только очередь swappiness/
# page-cluster. Файл создаётся только при полном отсутствии свопа.
#awg_optimize_nic — влита в step_nic (EXT_IF по дефолт-маршруту, защита от
# совпадения с AWG_IF, подсказка по персистентности через nmcli).
#kernel.printk — добавлен в step_printk: наблюдаемая проблема спама VNC-консоли
# от fail2ban (BLOCK-строки) на всех ОС, не только в связке с awg.
#-> :agent (2026-12-18 23:45) END.

#-> Agent (2026-12-19 00:35) START:
# v0.2.1: правки по файлу пользователя (PROGRAM + рестайл функций вывода
# приняты как есть). Исправления:
# 1. КРИТИЧНО: в правленном файле потерялись SYSCTL_TMP и trap — queue_group
#    писала бы в пустую переменную (">> ''" падает с ошибкой redirect).
#    Восстановлены после run_cmd ниже.
# 2. kernel.printk: sysctl -n возвращает значения через ТАБУЛЯЦИЮ ("3\t4\t1\t3"),
#    PRINTK задана через пробелы — сравнение всегда было ложным, шаг
#    предлагался заново при каждом запуске. cur нормализуется tr '\t' ' ',
#    wval из конфига тримируется только по краям (не внутри).
# 3. printk теперь виден СРАЗУ: добавлен в step_audit, а сам шаг перенесён
#    сразу после аудита (раньше был в конце, после step_nic — пользователь
#    выходил, не дойдя). Шаг самодостаточен: одобрение = запись в
#    /etc/sysctl.conf + sysctl -w, от очереди apply не зависит.
# 4. confirm: подсказка "используйте -y" заменена на реальный способ —
#    AUTO=1 (./awg-tune.sh 1); флага -y у скрипта нет.
# 5. step_apply: legacy_prune вызывалась только при нулевом коде sysctl -p —
#    при частичном отказе (например, nf_conntrack не загружен) чистка молча
#    пропускалась. Теперь запускается всегда после записи файла: значения
#    уже закреплены в нашем 99-файле, сирот не будет; о частичном применении — warn.
#-> :agent (2026-12-19 00:35) END.

AWG_IF="awg31"                        # имя интерфейса AWG (правьте под машину)
AWG_SERVICE="awg-quick@${AWG_IF}"
SYSCTL_FILE="/etc/sysctl.d/99-awg-tune.conf"
EXT_IF=""                             # основной NIC; определяется в step_pre по дефолт-маршруту

#-> Значения тюнинга:
IP_FORWARD=1                         # v4-форвардинг — site-to-site: обязателен
IP6_FORWARD=1
DISABLE_IPV6=0                       # 1 = выключить ipv6 (влияло на старые ветки)
CT_MAX=262144                        # nf_conntrack_max (часто дефолт 65k)
CT_UDP_TIMEOUT=120                   # дефолт 30 с
CT_UDP_TIMEOUT_STREAM=300            # дефолт 180 с
CT_TCP_EST=7440                      # дефолт 5 суток — забивает таблицу
RMEM_MAX=16777216                    # UDP-буферы (дефолт 212992)
WMEM_MAX=16777216
NETDEV_BACKLOG=4096                  # дефолт 1000
MTU_PROBING=1                        # TCP через туннель с кривым MTU
SWAPPINESS=10
PAGE_CLUSTER=1                       # из старого: меньше чтений при своп-ин
#-> rp_filter: 0 = без reverse-path (асимметрия ломает WG).
#   Вариант из старых оптимизаций: 2 (loose mode) — проверка source IP по
#   ЛЮБОМУ маршруту, а не строго через тот же интерфейс. Strict (=1) ломает
#   routing на хостерах, где шлюз в другой подсети, чем IP VPS (Hetzner и
#   подобные). Loose безопасен: подделанный source отсеется, если маршрута
#   к нему нет вообще. Discussion #41 (z036). Для своего сервера достаточно 0.
RP_FILTER=0
#-> Security (из старого 85/88):
TCP_SYNCOOKIES=1
TCP_SYN_BACKLOG=4096
TCP_SYN_RETRIES=5
TCP_SYNACK_RETRIES=2
TCP_RFC1337=1                        # защита от TIME-WAIT assassination
ICMP_ECHO_IGNORE_BCAST=1
ICMP_IGNORE_BOGUS=1
SYSRQ=0                              # из старого 88: sysrq выключен
QDISC="fq"                           # пара к BBR
CC="bbr"
PRINTK="3 4 1 3"                     # KERN_ERR на консоль: Format console default_msg min default

#-> Порядок каталогов: ранний → поздний (поздний перекрывает ранний).
#   /etc/sysctl.conf читается последним при sysctl --system, поэтому он сильнее ВСЕХ drop-in'ов, включая наш 99-awg-tune.conf.
SYSCTL_DIRS=( /usr/lib/sysctl.d /usr/local/lib/sysctl.d /run/sysctl.d /etc/sysctl.d )
SYSCTL_CONF_FILE="/etc/sysctl.conf"

#-> Telegram bot vars:
TG_NOTIFY=1
TG_CONFIG="/etc/awg-bot.conf"

[ "$TG_NOTIFY" = 1 ] && source "$TG_CONFIG" 2>/dev/null || true

LINE='━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
hdr() { cecho sB ${LINE}; cecho sW "  $*"; cecho sB ${LINE}; }
ok_box() { cecho sG ${LINE}; cecho sW "  $*"; cecho sG ${LINE}; }
cmd() { cecho sY "[✨]#: $(printf '%q ' "$@")" >&2; }
answer_box() { cprintf sW " ["; cprintf sY "⚡"; cecho sW "] $*"; }
ok() { local rc="$?" m="${1:-}"; [ -z "$m" ] && m="rc=${rc}"; [ "$rc" -eq 0 ] && ok_color " √ $m" || err_color " ✘ $m"; return "$rc"; }
log()  { cprintf sW " 📋"; cprintf sB " INFO:"; cprintf sW "["; cprintf sM "$PROGRAM"; cecho sW "] - $*."; }
warn() { cprintf sY " ⚡ WARN:" >&2; cprintf sW " ["; cprintf sM "$PROGRAM"; cprintf sW "] - $*." >&2; printf '\n' >&2; }
err()  { cprintf sR " ⚫ ERROR:" >&2; cprintf sW " ["; cprintf sM "$PROGRAM"; cprintf sW "] - $*!" >&2; printf '\n' >&2; }
die()  { cprintf sR " ❌ CRITICAL:"; cprintf sW "["; cprintf sM "$PROGRAM"; cprintf sW "] - $*!" >&2; printf '\n' >&2; exit 1; }
prompt_yn() { local s="[y/N/q]"; [ "${2,,}" = "y" ] && s="[Y/n/q]"; cprintf sW "$1 $s: "; }

#-> Агенту: tg_notify — одиночный sendMessage в чат ADMIN_ID из awg-bot.conf.
#   Молчать нельзя: die — нечитаемая конфа проявится на первом же уведомлении молчанием.
tg_notify() { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_notify: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="$*" >/dev/null; }
tg_ask()    { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_ask: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="${1:-Требуется подтверждение}" >/dev/null; die "tg_ask: ожидание ответа через getUpdates — не реализовано (заглушка)"; }

ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }

#-> Агенту: confirm — контракт: 0 = да, 1 = нет, "q"/"quit" = чистый выход из скрипта (exit 0).
#   НЕ exit ни при каком отказе (кроме q). AUTO=1 проходит насквозь. Пустой Enter = дефолт; нет tty = die.
confirm() {
  local a d="${2:-n}"
  [ "${AUTO:-0}" = "1" ] && { log "Автоподтверждение (AUTO=1)"; return 0; }
  [ -t 0 ] && [ -t 1 ] || die "Нет интерактивного терминала — используйте AUTO=1 (./awg-tune.sh 1)"
  read -r -p "$(prompt_yn "${1:-Уверены?}" "$d")" a < /dev/tty || die "Поток ввода закрыт — используйте AUTO=1 (./awg-tune.sh 1)"
  a="${a:-$d}"
  case "${a,,}" in
    q|quit) warn "Выход"; cprintf sW " 🔚 Очередь не применена.\n" >&2; exit 0 ;;
    y|yes) return 0 ;;
    *) warn "Отменено пользователем"; return 1 ;;
  esac
}

overlay_cmd() {
  local fork="$1"; shift; [ "$1" = "--" ] && shift
  local out rc v msg
  out="$("$@")"; rc=$?
  RC="$rc"; OUT="$out"
  if [ "$fork" = "--" ]; then
    if [ "$rc" -eq 0 ] && [[ "$out" =~ (${DEF_OK_RE}) ]]; then v=0; msg="$out"
    elif [ "$rc" -eq 0 ] && [ -z "$out" ]; then v=0; msg="успех без вывода"
    elif [[ "$out" =~ (${DEF_FAIL_RE}) ]] || [ "$rc" -ne 0 ]; then v=1; msg="$out"
    else
      [ "$dbg" -eq 1 ] && answer_box "Неожиданный вывод: ${out:-пусто}"
      [ "${TG_NOTIFY:-0}" = 1 ] && tg_notify "${me_name}: неожиданный вывод: ${out:-пусто}"
      v=1; msg=""
    fi
    [ "$v" -eq 0 ] && ok "$msg" || err "${msg:-неожиданный вывод}"
    return "$v"
  fi
  [[ "$(declare -p "$fork" 2>/dev/null)" == "declare -A"* ]] || die "overlay_cmd: '$fork' — не ассоциативный массив"
  local tk="${fork}[true]" fk="${fork}[false]" ak="${fork}[answer]"
  local ok_re="${!tk}" fail_re="${!fk}" ans_re="${!ak}"
  if [ "$rc" -eq 0 ] && [ -n "$ok_re" ] && [[ "$out" =~ ($ok_re) ]]; then v=0
  elif [ -n "$fail_re" ] && [[ "$out" =~ ($fail_re) ]]; then v=1
  elif [ "$rc" -ne 0 ]; then v=1
  else v=2; fi
  return "$v"
}
input_cmd() { [ "$dbg" -eq 1 ] && cmd "${@:3}"; overlay_cmd "$@"; }
run_cmd()   { [ "$dbg" -eq 1 ] && cmd "$@"; "$@"; }

#-> Agent (2026-12-19 00:35) START:
# ВАЖНО: в правленном файле пользователя потерялись SYSCTL_TMP и trap —
# queue_group писала бы в пустую переменную (">> ''" — ошибка redirect).
# Восстановлены: временный файл очереди + очистка по выходу (в т.ч. по q).
#-> :agent (2026-12-19 00:35) END.
SYSCTL_TMP="$(mktemp -t awg-tune-XXXXXX)"
trap 'rm -f "${SYSCTL_TMP:-}"' EXIT

#-> Очереди шагов: единые массивы. Из них же собирается MANAGED_KEYS
#   (см. build_managed_keys) — один источник правды для шагов, аудита и
#   чистки legacy. Меняешь ключ/цель — меняется всё сразу.
PAIRS_FORWARDING=( "net.ipv4.ip_forward=$IP_FORWARD" \
                   "net.ipv6.conf.all.forwarding=$IP6_FORWARD" )
PAIRS_CONNTRACK=( "net.netfilter.nf_conntrack_max=$CT_MAX" \
                  "net.netfilter.nf_conntrack_udp_timeout=$CT_UDP_TIMEOUT" \
                  "net.netfilter.nf_conntrack_udp_timeout_stream=$CT_UDP_TIMEOUT_STREAM" \
                  "net.netfilter.nf_conntrack_tcp_timeout_established=$CT_TCP_EST" )
PAIRS_BUFFERS=( "net.core.rmem_max=$RMEM_MAX" \
                "net.core.wmem_max=$WMEM_MAX" \
                "net.core.netdev_max_backlog=$NETDEV_BACKLOG" )
PAIRS_SECURITY=( "net.ipv4.tcp_syncookies=$TCP_SYNCOOKIES" \
                 "net.ipv4.tcp_max_syn_backlog=$TCP_SYN_BACKLOG" \
                 "net.ipv4.tcp_syn_retries=$TCP_SYN_RETRIES" \
                 "net.ipv4.tcp_synack_retries=$TCP_SYNACK_RETRIES" \
                 "net.ipv4.tcp_rfc1337=$TCP_RFC1337" \
                 "net.ipv4.icmp_echo_ignore_broadcasts=$ICMP_ECHO_IGNORE_BCAST" \
                 "net.ipv4.icmp_ignore_bogus_error_responses=$ICMP_IGNORE_BOGUS" \
                 "net.ipv4.conf.all.accept_redirects=0" \
                 "net.ipv4.conf.default.accept_redirects=0" \
                 "net.ipv4.conf.all.secure_redirects=0" \
                 "net.ipv4.conf.default.secure_redirects=0" \
                 "net.ipv4.conf.all.send_redirects=0" \
                 "net.ipv4.conf.default.send_redirects=0" \
                 "net.ipv4.conf.all.accept_source_route=0" \
                 "net.ipv4.conf.default.accept_source_route=0" \
                 "kernel.sysrq=$SYSRQ" )
PAIRS_BBR=( "net.core.default_qdisc=$QDISC" \
            "net.ipv4.tcp_congestion_control=$CC" )
PAIRS_MISC=( "net.ipv4.tcp_mtu_probing=$MTU_PROBING" \
             "net.ipv4.conf.all.rp_filter=$RP_FILTER" \
             "net.ipv4.conf.default.rp_filter=$RP_FILTER" )
PAIRS_SWAP=( "vm.swappiness=$SWAPPINESS" \
             "vm.page-cluster=$PAGE_CLUSTER" )

#-> IPv6-redirects: только если ipv6 не выключен (ветка из старого 85).
#   При DISABLE_IPV6=1 ключи в MANAGED_KEYS не попадают — чистка их не тронет.
if [ "$DISABLE_IPV6" = "0" ]; then
    PAIRS_SECURITY+=( "net.ipv6.conf.all.accept_redirects=0" \
                      "net.ipv6.conf.default.accept_redirects=0" )
fi

#-> build_managed_keys — MANAGED_KEYS из всех PAIRS_*.
#   vm.swappiness встречается ТОЛЬКО в PAIRS_SWAP (в step_misc не дублируем).
build_managed_keys() {
    MANAGED_KEYS=()
    local a p arr
    for a in PAIRS_FORWARDING PAIRS_CONNTRACK PAIRS_BUFFERS PAIRS_MISC PAIRS_SECURITY PAIRS_BBR PAIRS_SWAP; do
        eval "arr=(\"\${${a}[@]}\")"
        for p in "${arr[@]}"; do
            MANAGED_KEYS+=("${p%%=*}")
        done
    done
}
build_managed_keys

is_managed() {
    local k="$1" m
    for m in "${MANAGED_KEYS[@]}"; do [ "$m" = "$k" ] && return 0; done
    return 1
}

#-> sysctl_defs <ключ> — все определения ключа во всех известных конфигах в порядке приоритета: "файл = значение".
#   Последняя строка — вероятный победитель (поздние записи применяются поверх ранних).
sysctl_defs() {
    local key="$1" pat d f line
    pat="${key//./\\.}"
    for d in "${SYSCTL_DIRS[@]}"; do
        [ -d "$d" ] || continue
        for f in "$d"/*.conf; do
            [ -e "$f" ] || continue
            # 99-sysctl.conf — симлинк на sysctl.conf: не дублируем
            [ "$(readlink -f "$f" 2>/dev/null)" = "$SYSCTL_CONF_FILE" ] && continue
            while IFS= read -r line; do
                printf '%s = %s\n' "$f" "${line#*=}"
            done < <(grep -hE "^[[:space:]]*${pat}[[:space:]]*=" "$f" 2>/dev/null)
        done
    done
    if [ -f "$SYSCTL_CONF_FILE" ]; then
        while IFS= read -r line; do
            printf '%s = %s\n' "$SYSCTL_CONF_FILE" "${line#*=}"
        done < <(grep -hE "^[[:space:]]*${pat}[[:space:]]*=" "$SYSCTL_CONF_FILE" 2>/dev/null)
    fi
}

#-> beats_ours <файл> — 0, если файл перекроет наш SYSCTL_FILE при загрузке.
beats_ours() {
    local f="$1"
    [ "$f" = "$SYSCTL_CONF_FILE" ] && return 0
    [ "$(dirname "$f")" = "$(dirname "$SYSCTL_FILE")" ] \
        && [[ "$(basename "$f")" > "$(basename "$SYSCTL_FILE")" ]] && return 0
    return 1
}

#-> comment_key_in <ключ> <файл> — закомментировать строки ключа в файле.
#   Файлы, где что-то комментировалось, копятся в TOUCHED_FILES: если один и
#   тот же файл затронут в разных шагах, legacy_prune видит актуальную картину.
TOUCHED_FILES=()
comment_key_in() {
    local key="$1" file="$2" pat="${1//./\\.}" t
    cp -a "$file" "${file}.awg-tune.bak" || return 1
    sed -i -E "s|^[[:space:]]*${pat}[[:space:]]*=.*|# & — закомментировано awg-tune $(date +%F)|" "$file"
    for t in "${TOUCHED_FILES[@]}"; do [ "$t" = "$file" ] && return 0; done
    TOUCHED_FILES+=("$file")
    return 0
}

#-> Agent (2026-12-18 23:46) START:
# ПАТЧ plan_key (v0.2.0): если ключ уже имеет целевое значение в ядре И
# закреплён в чужом (не нашем) конфиге — раньше он пропускался, и после
# legacy_prune оказывался закомментирован в старом файле, а в наш 99-файл
# не попадал → после ребута откатился бы в дефолт (осиротевший ключ).
# Теперь: ключ, закреплённый не в SYSCTL_FILE и не в SYSCTL_CONF_FILE,
# переносится к нам ВСЕГДА — даже при совпадении значений. Перенос и
# комментирование идут в связке; заодно в наш файл попадает актуальная цель.
#-> :agent (2026-12-18 23:46) END.

#-> plan_key <ключ> <цель> — анализ: где задан, что в ядре, есть ли конфликт.
#   0 = ставить в очередь, 1 = пропускать. Единственный вопрос задаёт
#   в случае "конфиг верхнего приоритета перекроет нашу запись".
plan_key() {
    local key="$1" target="$2" kern defs winner wfile wval n d
    kern="$(sysctl -n "$key" 2>/dev/null)"
    defs="$(sysctl_defs "$key")"

    if [ -z "$kern" ] && [ -z "$defs" ]; then
        answer_box "  $key: недоступен в ядре — пропускаем"
        return 1
    fi

    if [ -n "$defs" ]; then
        winner="$(printf '%s\n' "$defs" | tail -n 1)"
        wfile="${winner%% = *}"
        wval="${winner#* = }"
        wval="${wval%%#*}"; wval="${wval%%;*}"
        wval="$(printf '%s' "$wval" | tr -d '[:space:]')"
    fi

    if [ -z "$defs" ]; then
        if [ "$kern" = "$target" ]; then
            answer_box "  $key: в ядре уже $target, но нигде не закреплено — закрепим в $(basename "$SYSCTL_FILE")"
        else
            answer_box "  $key: в ядре $kern (дефолт), в конфигах нет — добавляем $target"
        fi
        return 0
    fi

    n="$(printf '%s\n' "$defs" | wc -l)"
    if [ "$wval" = "$target" ] && [ "$kern" = "$target" ]; then
        if [ "$wfile" != "$SYSCTL_FILE" ] && [ "$wfile" != "$SYSCTL_CONF_FILE" ]; then
            #-> Патч: перенос к нам, иначе после чистки legacy ключ осиротеет.
            answer_box "  $key: уже $target, но закреплено в $wfile — переносим в $(basename "$SYSCTL_FILE")"
            return 0
        fi
        answer_box "  $key: уже $target, закреплено в $wfile — пропускаем"
        return 1
    fi
    if [ "$wval" = "$target" ]; then
        answer_box "  $key: в конфигах уже $target ($wfile), но в ядре сейчас $kern — добавим в очередь, apply вернёт"
        return 0
    fi

    answer_box "  $key: в ядре $kern, цель $target"
    if [ "$n" -gt 1 ]; then
        warn "$key: перекрытие — ключ задан в $n файлах; при загрузке побеждает последний по порядку"
        while IFS= read -r d; do answer_box "      $d"; done <<< "$defs"
    else
        answer_box "      закреплено: $wfile = $wval"
    fi
    if beats_ours "$wfile"; then
        warn "$key: $wfile применится ПОСЛЕ $(basename "$SYSCTL_FILE") и перекроет нашу запись при загрузке"
        if confirm "      Закомментировать строку в $wfile (бэкап: ${wfile}.awg-tune.bak)?" "y"; then
            comment_key_in "$key" "$wfile" && ok "Закомментировано: $wfile ($key)"
        else
            warn "Оставлено: после ребута $key может снова откатиться на $wval"
        fi
    fi
    answer_box "      добавляем в очередь: $key = $target"
    return 0
}

#-> Очередь шага: plan_key на каждую пару, единое подтверждение, запись в TMP.
queue_group() {
    local title="$1"; shift
    local -a queue=() p
    for p in "$@"; do
        plan_key "${p%%=*}" "${p#*=}" && queue+=("$p")
    done
    if [ "${#queue[@]}" -eq 0 ]; then
        log "$title: менять нечего — всё совпадает или недоступно"
        return 0
    fi
    confirm "Добавить ${#queue[@]} ключ(ей) в очередь?" "y" || { warn "$title: шаг пропущен"; return 0; }
    for p in "${queue[@]}"; do printf '%s = %s\n' "${p%%=*}" "${p#*=}" >> "$SYSCTL_TMP"; done
    ok "В очереди: $title (${#queue[@]})"
}

#-> Agent (2026-12-18 23:47) START:
# legacy_files: файлы /etc/sysctl.d/NN-*amneziawg*.conf (регистронезависимо —
# ловит и 85-...-IP-tcpIP.conf), исключая наш SYSCTL_FILE и симлинки на
# /etc/sysctl.conf (99-sysctl.conf).
# Политика: наши ключи — комментируем (значение уже у нас), неуправляемые —
# оставляем с предупреждением (мы не знаем, зачем их ставили; молча удалять
# — ломать чужую настройку), файл — удаляем ТОЛЬКО если активных строк
# не осталось. /etc/sysctl.conf не трогаем никогда.
#-> :agent (2026-12-18 23:47) END.

legacy_files() {
    local f base rf
    for f in /etc/sysctl.d/*.conf; do
        [ -e "$f" ] || continue
        rf="$(readlink -f "$f" 2>/dev/null)"
        [ "$rf" = "$SYSCTL_FILE" ] && continue
        [ "$rf" = "$SYSCTL_CONF_FILE" ] && continue
        base="$(basename "$f")"
        echo "$base" | grep -qiE '^[0-9]{2,3}-.*amneziawg' || continue
        echo "$f"
    done
}

step_pre() {
    hdr "Предпроверка"
    [ "$(id -u)" -eq 0 ] || die "Запускайте от root"
    ip link show "$AWG_IF" >/dev/null 2>&1 || warn "Интерфейс ${AWG_IF} не существует — продолжаем, но помним об этом"
    systemctl is-active --quiet "$AWG_SERVICE" || warn "Служба ${AWG_SERVICE} не активна"
    sysctl -n net.netfilter.nf_conntrack_max >/dev/null 2>&1 || warn "nf_conntrack не загружен — conntrack-шаг применится, но часть параметров недоступна"
    #-> Основной NIC: первый интерфейс дефолт-маршрута. Совпадение с AWG_IF —
    #   подозрительно, шаг NIC в этом случае откажется сам.
    EXT_IF="$(ip -4 route show default 2>/dev/null | awk '{print $5; exit}')"
    if [ -n "$EXT_IF" ]; then
        log "Основной NIC (по дефолт-маршруту): $EXT_IF"
        [ "$EXT_IF" = "$AWG_IF" ] && warn "EXT_IF совпал с ${AWG_IF} — проверьте определение"
    else
        warn "Не удалось определить основной NIC (нет дефолт-маршрута?) — шаг NIC будет пропущен"
    fi
    #-> Скан legacy-конфигов: без изменений, просто предупреждение —
    #   разбор произойдёт в legacy_prune ПОСЛЕ apply (см. комментарий выше).
    local f
    while IFS= read -r f; do
        warn "Legacy-конфиг: $f — будет разобран после применения очереди"
    done < <(legacy_files)
    ok "Предпроверка завершена"
}

#-> Agent (2026-12-18 23:48) START:
# step_audit — полная картина по всем управляемым ключам ДО изменений и до
# первого вопроса: где закреплено, кто победит при загрузке. Решения по
# конфликтам пользователь принимает в соответствующих шагах ниже, здесь
# только показ. Если картина не нравится — выход по q в любом confirm.
#-> :agent (2026-12-18 23:48) END.

step_audit() {
    hdr "Аудит управляемых ключей (текущее состояние)"
    local k kern defs winner wfile wval mark
    for k in "${MANAGED_KEYS[@]}"; do
        kern="$(sysctl -n "$k" 2>/dev/null)"
        defs="$(sysctl_defs "$k")"
        if [ -n "$defs" ]; then
            winner="$(printf '%s\n' "$defs" | tail -n 1)"
            wfile="${winner%% = *}"
            wval="$(printf '%s' "${winner#* = }" | tr -d '[:space:]')"
            mark=""
            beats_ours "$wfile" && mark=" [⚠ перекроет нас]"
            printf '%s: ядро %s, закреплено %s = %s%s\n' "$k" "${kern:-н/д}" "$wfile" "$wval" "$mark"
        else
            printf '%s: ядро %s, в конфигах нет\n' "$k" "${kern:-н/д}"
        fi
    done
    #-> Agent (2026-12-19 00:35) START:
    # kernel.printk добавлен в аудит: раньше шаг находился в конце прогона
    # (после step_nic), пользователь мог выйти, так его и не увидев. Теперь
    # он виден здесь, а сам шаг — сразу после аудита.
    #-> :agent (2026-12-19 00:35) END.
    local pk_w pk_wfile pk_wval pk_mark pk_cur
    pk_cur="$(sysctl -n kernel.printk 2>/dev/null | tr '\t' ' ')"
    pk_defs="$(sysctl_defs kernel.printk)"
    if [ -n "$pk_defs" ]; then
        pk_w="$(printf '%s\n' "$pk_defs" | tail -n 1)"
        pk_wfile="${pk_w%% = *}"
        pk_wval="$(printf '%s' "${pk_w#* = }" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        pk_mark=""
        beats_ours "$pk_wfile" && pk_mark=" [⚠ перекроет нас]"
        printf '%s: ядро %s, закреплено %s = %s%s\n' "kernel.printk" "${pk_cur:-н/д}" "$pk_wfile" "$pk_wval" "$pk_mark"
    else
        printf '%s: ядро %s, в конфигах нет\n' "kernel.printk" "${pk_cur:-н/д}"
    fi
    answer_box "Конфликты разбираются в шагах ниже; выход в любой момент — q"
}

step_forwarding() { hdr "Форвардинг";       queue_group "Форвардинг" "${PAIRS_FORWARDING[@]}"; }
step_conntrack()  { hdr "Conntrack";        queue_group "Conntrack"  "${PAIRS_CONNTRACK[@]}"; }
step_buffers()    { hdr "Буферы";           queue_group "Буферы"     "${PAIRS_BUFFERS[@]}"; }
step_security()   { hdr "TCP/IP hardening, redirects, source_route, sysrq"; queue_group "Security" "${PAIRS_SECURITY[@]}"; }

step_bbr() {
    hdr "BBR congestion control"
    #-> BBR должен быть в списке доступных; иначе sysctl -p честно отработает,
    #   но ключи молча не применятся — лучше пропустить шаг сразу.
    if ! sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null | grep -qw "$CC"; then
        warn "BBR недоступен в ядре (нет в tcp_available_congestion_control) — шаг пропущен"
        return 0
    fi
    queue_group "BBR" "${PAIRS_BBR[@]}"
}

#-> Agent (2026-12-18 23:49) START:
# step_misc БЕЗ vm.swappiness: swappiness и page-cluster переехали в
# step_swap (одна тема — один шаг, меньше расползания по массивам).
#-> :agent (2026-12-18 23:49) END.

step_misc()       { hdr "MTU probing, rp_filter (all/default)"; queue_group "Misc" "${PAIRS_MISC[@]}"; }

#-> Agent (2026-12-18 23:49) START:
# step_swap: у пользователя swap в отдельном разделе — по фен-шую это лучший
# вариант (быстрее файла, не фрагментирует ФС, диск не растёт). Раздел не
# трогаем НИКОГДА; swap-файл создаётся только при полном отсутствии свопа
# (старая логика: RAM <= 2048 → 1024M, иначе 512M; точный awk-матч fstab —
# игнор комментариев и частичных совпадений вида /swapfile.bak).
# Если своп есть (раздел или файл) — только sysctl-очередь swappiness/
# page-cluster. Ключи в очереди ВСЕГДА, даже при отказе от создания файла.
#-> :agent (2026-12-18 23:49) END.

step_swap() {
    hdr "Swap и swappiness"
    local total cur target_mb
    total="$(free -m | awk '/^Mem:/ {print $2}')"
    cur="$(free -m | awk '/^Swap:/ {print $2}')"
    if [ -n "$cur" ] && [ "$cur" -gt 0 ] 2>/dev/null; then
        if swapon --show=NAME,TYPE --noheadings 2>/dev/null | awk '{print $2}' | grep -qw partition; then
            log "Swap-раздел уже используется (${cur} MiB) — по фен-шую: не трогаем, файл не создаём"
        else
            log "Swap уже есть (${cur} MiB) — ничего не создаём"
        fi
        queue_group "Swap (только sysctl)" "${PAIRS_SWAP[@]}"
        return 0
    fi
    #-> Свопа нет вовсе: предложение создать файл по старой логике.
    if [ "$total" -le 2048 ]; then target_mb=1024; else target_mb=512; fi
    answer_box "  Swap отсутствует, RAM ${total} MiB → предлагаем /swapfile ${target_mb} MiB"
    if confirm "Создать /swapfile ${target_mb} MiB и добавить в fstab?" "y"; then
        run_cmd dd if=/dev/zero of=/swapfile bs=1M count="$target_mb" status=none || { err "Не удалось создать /swapfile"; return 1; }
        run_cmd chmod 600 /swapfile
        run_cmd mkswap /swapfile >/dev/null || { err "mkswap не прошёл"; return 1; }
        run_cmd swapon /swapfile || { err "swapon не прошёл"; return 1; }
        # Точный матч: игнорим комментарии и частичные совпадения (/swapfile.bak, старые записи в комментах)
        if ! awk '!/^[[:space:]]*#/ && $1 == "/swapfile" && $3 == "swap" {found=1} END {exit !(found+0)}' /etc/fstab; then
            echo '/swapfile none swap sw 0 0' >> /etc/fstab
            ok "/swapfile добавлен в fstab"
        else
            log "/swapfile уже в fstab"
        fi
    else
        warn "Создание swap пропущено — sysctl-очередь всё равно можно принять ниже"
    fi
    queue_group "Swap (swappiness/page-cluster)" "${PAIRS_SWAP[@]}"
}

step_rpfilter_runtime() {
    hdr "rp_filter на живом интерфейсе ($AWG_IF)"
    local cur; cur="$(sysctl -n "net.ipv4.conf.${AWG_IF}.rp_filter" 2>/dev/null)"
    if [ -z "$cur" ]; then warn "Интерфейс ${AWG_IF} не существует — шаг пропущен"; return 0; fi
    if [ "$cur" = "$RP_FILTER" ]; then log "rp_filter на ${AWG_IF} уже ${RP_FILTER}"; return 0; fi
    answer_box "  rp_filter на ${AWG_IF}: сейчас $cur, цель $RP_FILTER"
    confirm "sysctl -w net.ipv4.conf.${AWG_IF}.rp_filter=${RP_FILTER}?" "y" \
        && run_cmd sysctl -w "net.ipv4.conf.${AWG_IF}.rp_filter=${RP_FILTER}" || warn "Шаг пропущен"
}

#-> Agent (2026-12-18 23:50) START:
# step_nic — влит из старой awg_optimize_nic. EXT_IF определяется в step_pre
# по дефолт-маршруту (в старой функции передавался переменной ifext).
# Отказ GRO/GSO/TSO не считается фатальным — на virtio часть offloads
# не поддерживается. Runtime-only: персистентность — подсказка через nmcli
# (имя коннекта пользователь смотрит сам: nmcli con show).
#-> :agent (2026-12-18 23:50) END.

step_nic() {
    hdr "NIC offloads ($EXT_IF): GRO/GSO/TSO off"
    if [ -z "$EXT_IF" ]; then warn "Основной NIC не определён — шаг пропущен"; return 0; fi
    [ "$EXT_IF" = "$AWG_IF" ] && { warn "EXT_IF совпал с ${AWG_IF} — вероятно, ошибка определения; шаг пропущен"; return 0; }
    if ! command -v ethtool >/dev/null 2>&1; then warn "ethtool не найден — шаг пропущен (dnf install ethtool)"; return 0; fi
    if ! ip link show "$EXT_IF" >/dev/null 2>&1; then warn "Интерфейс $EXT_IF не существует — шаг пропущен"; return 0; fi
    answer_box "  Отключение offloads на $EXT_IF — могут мешать VPN-трафику"
    confirm "ethtool -K $EXT_IF gro off gso off tso off?" "y" || { warn "NIC: шаг пропущен"; return 0; }
    local o
    for o in gro gso tso; do
        run_cmd ethtool -K "$EXT_IF" "$o" off 2>/dev/null || warn "$o: не поддерживается/уже выключен"
    done
    ok "NIC offloads выключены (runtime). Персистентно: nmcli con mod <коннект> ethtool.feature-gro off ethtool.feature-gso off ethtool.feature-tso off"
}

#-> Agent (2026-12-18 23:51) START:
# step_printk — влит из старой awg_optimize_sysctl_kernel_printk, НО:
# пишем в /etc/sysctl.conf (по пожеланию: файл непобеждаем — читается
# последним). Проверяем sysctl_defs: если printk уже закреплён где-то
# (в т.ч. со значением без нашего форматирования) — комментируем там
# (бэкап) и пишем наш. Runtime применяется сразу sysctl -w: fail2ban-спам
# в VNC-консоли прекращается без ребута. Печатается отдельно от очереди —
# LOCAL_WRITE тоже пишет его отдельно (флаг PRINTK_DONE).
#-> :agent (2026-12-18 23:51) END.

PRINTK_DONE=0
step_printk() {
    hdr "kernel.printk — тихая VNC-консоль (файл: /etc/sysctl.conf)"
    local cur defs winner wfile wval
    #-> sysctl -n печатает printk через ТАБУЛЯЦИЮ; PRINTK — через пробелы.
    #   Нормализуем cur, иначе сравнение всегда ложно (v0.2.1).
    cur="$(sysctl -n kernel.printk 2>/dev/null | tr '\t' ' ')"
    defs="$(sysctl_defs kernel.printk)"
    if [ -n "$defs" ]; then
        winner="$(printf '%s\n' "$defs" | tail -n 1)"
        wfile="${winner%% = *}"
        #-> Только края, не внутренние пробелы: printk — многословное значение.
        wval="$(printf '%s' "${winner#* = }" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        answer_box "  kernel.printk: ядро ${cur:-н/д}, закреплено в $wfile = $wval"
        if [ "$wval" = "$PRINTK" ] && [ "$wfile" = "$SYSCTL_CONF_FILE" ] && [ "$cur" = "$PRINTK" ]; then
            log "kernel.printk уже ${PRINTK} в /etc/sysctl.conf — пропускаем"
            return 0
        fi
        confirm "Перенести kernel.printk=${PRINTK} в /etc/sysctl.conf (бэкап: ${wfile}.awg-tune.bak)?" "y" || { warn "kernel.printk: шаг пропущен"; return 0; }
        comment_key_in kernel.printk "$wfile" && ok "Закомментировано: $wfile (kernel.printk)"
    elif [ "$cur" = "$PRINTK" ]; then
        answer_box "  kernel.printk: в ядре уже ${PRINTK}, но нигде не закреплено — закрепим в /etc/sysctl.conf"
    else
        answer_box "  kernel.printk: ядро ${cur:-н/д} (дефолт), в конфигах нет — добавим ${PRINTK}"
    fi
    #-> На случай незакреплённой копии в sysctl.conf (defs её уже увидел бы,
    #   но перестраховка перед дописыванием): комментим старое, пишем новое.
    if grep -qE '^[[:space:]]*kernel\.printk[[:space:]]*=' "$SYSCTL_CONF_FILE" 2>/dev/null; then
        comment_key_in kernel.printk "$SYSCTL_CONF_FILE"
    fi
    {
        echo ""
        echo "#-> Подавление kernel warning/notice в VNC-консоли хостера (awg-tune $(date +%F)):"
        echo "# Без этого fail2ban-блокировки спамят VNC строками [BLOCK], консоль непригодна."
        echo "# Format: console_loglevel default_msg_loglevel min_console_loglevel default_console_loglevel"
        echo "# Значение 3 = KERN_ERR — на консоль только ошибки и критические (Discussion #41 (z036))."
        echo "kernel.printk = $PRINTK"
    } >> "$SYSCTL_CONF_FILE"
    run_cmd sysctl -w "kernel.printk=${PRINTK}"
    PRINTK_DONE=1
    ok "kernel.printk записан в /etc/sysctl.conf и применён"
}

step_apply() {
    hdr "Применение"
    [ -s "$SYSCTL_TMP" ] || { log "Ни один шаг не одобрен — применять нечего"; return 0; }
    echo "--------------- Очередь ---------------"; cat "$SYSCTL_TMP"; echo "---------------------------------------"
    confirm "Записать в ${SYSCTL_FILE} и применить (sysctl -p)?" "y" || { log "Применение отменено — система не изменена"; return 0; }
    run_cmd install -m 644 "$SYSCTL_TMP" "$SYSCTL_FILE"
    #-> sysctl -p <файл>, НЕ --system: тот печатает десятки строк со всех
    #   файлов и роняет overlay в "неожиданный вывод". run_cmd — сырой показ.
    #-> Agent (2026-12-19 00:35) START:
    # Ненулевой код sysctl -p (частичный отказ, например nf_conntrack не
    # загружен) больше НЕ отменяет чистку legacy: значения уже закреплены
    # в нашем 99-файле и подхватятся при загрузке — сирот не будет.
    #-> :agent (2026-12-19 00:35) END.
    if run_cmd sysctl -p "$SYSCTL_FILE"; then
        legacy_prune
    else
        warn "sysctl -p завершился с ошибкой — часть ключей могла не примениться сейчас, но закреплена в $(basename "$SYSCTL_FILE")"
        legacy_prune
    fi
    return 0
}

#-> Agent (2026-12-18 23:52) START:
# legacy_prune — чистка старых NN-*amneziawg*.conf. Вызывается ТОЛЬКО из
# step_apply после успешной записи очереди в SYSCTL_FILE: иначе получится
# "ключи закомментированы в старых файлах, а новый не записан" — ключи
# останутся вообще без источника значения.
# Логика по файлу:
#   - активных строк нет (мёртвый) → предложение удалить (с .bak)
#   - только неуправляемые → не трогаем, показываем с предупреждением
#   - есть наши ключи → комментируем разом (одно подтверждение на файл);
#     если после комментирования активных строк не осталось — предложение
#     удалить файл. /etc/sysctl.conf в этой функции не участвует.
#-> :agent (2026-12-18 23:52) END.

legacy_prune() {
    hdr "Legacy-конфиги: чистка (51/85/88/91 *amneziawg*)"
    local -a files=()
    local f base line key u
    while IFS= read -r f; do files+=("$f"); done < <(legacy_files)
    if [ "${#files[@]}" -eq 0 ]; then
        log "Legacy-конфигов amneziawg не найдено — чистить нечего"
        return 0
    fi
    for f in "${files[@]}"; do
        base="$(basename "$f")"
        local -a managed=() unmanaged=()
        while IFS= read -r line; do
            key="$(printf '%s' "${line%%=*}" | sed 's/[[:space:]]//g')"
            [ -z "$key" ] && continue
            if is_managed "$key"; then
                managed+=("$key")
            else
                unmanaged+=("$line")
            fi
        done < <(grep -vE '^[[:space:]]*(#|$)' "$f")

        if [ "${#managed[@]}" -eq 0 ] && [ "${#unmanaged[@]}" -gt 0 ]; then
            warn "$base: содержит только неуправляемые ключи — оставляем как есть:"
            for u in "${unmanaged[@]}"; do answer_box "      $u"; done
            answer_box "      (за них скрипт не отвечает; удаление вручную)"
            continue
        fi
        if [ "${#managed[@]}" -eq 0 ]; then
            answer_box "  $base: активных ключей нет (мёртвый файл)"
            if confirm "Удалить $f (бэкап: ${f}.awg-tune.bak)?" "y"; then
                cp -a "$f" "${f}.awg-tune.bak" && run_cmd rm -f "$f" && ok "Удалён: $base"
            else
                log "Оставлено: $base"
            fi
            continue
        fi
        answer_box "  $base: наши ключи: ${managed[*]}"
        if [ "${#unmanaged[@]}" -gt 0 ]; then
            warn "$base: неуправляемые ключи (останутся в файле):"
            for u in "${unmanaged[@]}"; do answer_box "      $u"; done
        fi
        if confirm "Закомментировать наши ключи в $base (бэкап: ${f}.awg-tune.bak)?" "y"; then
            local k2 rc_all=0
            for k2 in "${managed[@]}"; do
                comment_key_in "$k2" "$f" || rc_all=1
            done
            [ "$rc_all" -eq 0 ] && ok "Закомментировано: $base" || err "Не всё закомментировалось: $base"
        else
            warn "Оставлено: $base (применяется раньше нашего файла — мёртвый груз, но после удаления 99-файла эти значения снова станут активными)"
        fi
        # Если активных строк не осталось и файл не корневой — предложить удаление
        if [ "${#unmanaged[@]}" -eq 0 ] && ! grep -qvE '^[[:space:]]*(#|$)' "$f"; then
            if confirm "В $base не осталось активных строк — удалить файл (бэкап: ${f}.awg-tune.bak)?" "y"; then
                cp -a "$f" "${f}.awg-tune.bak" && run_cmd rm -f "$f" && ok "Удалён: $base"
            else
                log "Оставлено: $base"
            fi
        fi
    done
}

step_verify() {
    hdr "Проверка (фактические значения ядра)"
    local k
    for k in net.ipv4.ip_forward net.ipv6.conf.all.forwarding net.netfilter.nf_conntrack_max net.netfilter.nf_conntrack_udp_timeout net.core.rmem_max net.ipv4.tcp_mtu_probing net.ipv4.tcp_max_syn_backlog net.core.default_qdisc net.ipv4.tcp_congestion_control vm.swappiness vm.page-cluster kernel.printk; do
        printf '%-46s = %s\n' "$k" "$(sysctl -n "$k" 2>/dev/null || echo н/д)"
    done
}

#-> Agent (2026-12-18 23:53) START:
# local_write — LOCAL_WRITE=1: копия одобренной очереди в текущую папку
# (имя как у SYSCTL_FILE) + kernel.printk, если шаг одобрен. Независимо от
# AUTO. Пишется то, что ОДОБРЕНО (SYSCTL_TMP), даже если apply был отменён —
# это черновик для ручного переноса на машины, недоступные при ребуте.
#-> :agent (2026-12-18 23:53) END.

local_write() {
    [ "${LOCAL_WRITE:-0}" = "1" ] || return 0
    local out="${PWD}/$(basename "$SYSCTL_FILE")"
    if [ -s "$SYSCTL_TMP" ]; then
        cp -f "$SYSCTL_TMP" "$out" && ok "Очередь сохранена: $out"
        if [ "$PRINTK_DONE" = "1" ]; then
            printf 'kernel.printk = %s\n' "$PRINTK" >> "$out"
            ok "kernel.printk дописан в $out"
        fi
        log "Скопируйте файл в /etc/sysctl.d на недоступных при ребуте машинах и примените sysctl -p"
    else
        log "LOCAL_WRITE=1, но очередь пуста — записывать нечего"
    fi
}

#-> Точка входа: AUTO — первый аргумент (1/0), можно и через env AUTO=1.
case "${1:-}" in
    0|1) AUTO="$1"; shift ;;
esac

[ "${me_name}" != "awg-tune.sh" ] && ([ "$1" = "-h" ] || [ "$1" = "--help" ]) && { cecho sW "$(sed -n '/#-> HELP:/,/#-> END-HELP:/p' "${SELF}" | sed '1d;$d;s/^# \{0,1\}//')"; exit 0; }

step_pre
step_audit
#-> Agent (2026-12-19 00:35) START:
# step_printk перенесён сюда (был в конце, после step_nic): пользователь
# выходил из скрипта, так printk и не увидев. Шаг самодостаточен — одобрение
# означает немедленную запись в /etc/sysctl.conf и sysctl -w, от очереди
# apply не зависит, порядок относительно sysctl-шагов не важен.
#-> :agent (2026-12-19 00:35) END.
step_printk
step_forwarding
step_conntrack
step_buffers
step_security
step_bbr
step_misc
step_swap
step_rpfilter_runtime
step_nic
step_apply
step_verify
local_write

#-> Агенту:
# Ниже — история объединения старых оптимизаций (v0.2.0).
#
# awg_optimize_sysctl_ip_tcpip (85-...-IP-tcpIP.conf) →
#   влита: forwarding уже был; rp_filter (2/loose vs 0 — см. RP_FILTER);
#   hardening (syncookies/syn_backlog/retries/rfc1337/icmp) и redirects/
#   secure/send_redirects/source_route → step_security; ipv6-redirects —
#   через DISABLE_IPV6. Файл 85 — в чистке legacy_prune.
#
# awg_optimize_sysctl_ip_tcp (88-...-security.conf) →
#   BBR+fq → step_bbr (с проверкой доступности); nf_conntrack_max=65536 —
#   НЕ перенесён (конфликтует с CT_MAX=262144); vm.swappiness=10 — уже в
#   PAIRS_SWAP; kernel.sysrq=0 → step_security.
#
# awg_optimize_sysctl_kernel_printk (91-...-kernel_printk.conf) →
#   переработан в step_printk: теперь пишем в /etc/sysctl.conf (по фен-шую —
#   непобеждаем), а не в drop-in. Файл 91 — в чистке legacy_prune.
#   v0.2.1: шаг перенесён сразу после step_audit (виден в начале прогона).
#
# awg_optimize_sysctl_minimal (51-...-forwarding.conf, --no-tweaks) →
#   отдельно не воссоздавалась: ip_forward уже есть; обе ветки DISABLE_IPV6
#   покрывают step_forwarding; интерактив и так позволяет оставить минимум.
#
# optimize_swap → step_swap (учтён swap-раздел: не трогаем; файл только
#   при полном отсутствии свопа; swappiness/page-cluster — всегда в очереди).
#
# awg_optimize_nic → step_nic (EXT_IF авто, защита от AWG_IF, подсказка
#   персистентности через nmcli).
#
# LOCAL_WRITE=1 → local_write (очередь + printk в текущую папку).
