#!/usr/bin/env bash

#-> HELP-CTL:
#
#    Управление службой:
#     - `sysctl [аргумент]`
#    Аргументы:
#     ----------
#     -e |enable.........Включить службу.
#     -d |disable........Выключить службу.
#     -en|enable-now.....Включить службу немедленно.
#     -dn|disable-now....Выключить службу немедленно.
#     -dr|daemon-rl......Перезапуск демона systemctl.
#     -s |start..........Запустить службу.
#     -k |stop...........Остановить службу.
#     -r |restart........Перезапустить службу.
#     -rl|reload.........Перечитать и применить конфиги.
#     -st|status.........Показать статус службы.
#     -j |journ..........Показать журнал службы.
#     -h |--help.........Эта справка.
#
#-> END-CTL:

set -o pipefail

### Colors:
###########
_c() { [ $# == 0 ] && printf "\e[0m" || printf "$1" | sed 's/\(.\)/\1;/g;s/\([SDIUFNHT]\)/2\1/g;s/\([KRGYBMCW]\)/3\1/g;s/\([krgybmcw]\)/4\1/g;y/SDIUFNHTsdiufnhtKRGYBMCWkrgybmcw/12345789123457890123456701234567/;s/^\(.*\);$/\\e[\1m/g'; }
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cecho() { printf "$(_c "$1")%b\033[0m\n" "$2"; }; ok_color() { cecho Gs "$*"; }; err_color() { cecho Rs "$*"; }; else cecho() { printf '%b\n' "$2"; }; ok_color() { echo "$*"; }; err_color() { echo "$*"; }; fi
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cprintf() { printf "$(_c "$1")%b\033[0m" "$2"; }; else cprintf() { printf '%b' "$2"; }; fi

### Переменные:
###############
#-> Dynamic vars:
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
SELF_DIR="$(dirname "${SELF}")"
PARENT_DIR="$(dirname "${SELF_DIR}")"

ME_SELF="${SELF##*/}"
ME_CLEAN="${ME_SELF%.*}"

me_name="${0##*/}"
ARGS=( "$@" )

#-> Static vars:
VERSION="1.0.0"
PROGRAM="nmcmd"
BIN_DIR="/usr/local/bin"
SYMLINKS=( "nmimport" "nmexport" "nmup" "nmdown" "nmreload" "nmdel" "nmls" "nmshow" "nmget" "nmmod" "nmctl" )
AUTO_MODE=0
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|Error|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

#-> Имя сервиса без того, что до "-", если есть
SERVICE="${SELF_DIR##*/}.service"
cli_exec="${SERVICE:-}"
systemctl_exec="systemctl"
STOP_START="N"

dbg=1

LINE='━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
hdr() { cecho sB ${LINE}; cecho sW "  $*"; cecho sB ${LINE}; }
ok_box() { cecho sG ${LINE}; cecho sW "  $*"; cecho sG ${LINE}; }
cmd() { cecho sY "[✨]#: $(printf '%q ' "$@")" >&2; }
answer_box() { cecho sY " ⚡ $*"; }
ok() { local rc="$?" m="${1:-}"; [ -z "$m" ] && m="rc=${rc}"; [ "$rc" -eq 0 ] && ok_color " √ $m" || err_color " ✘ $m"; return "$rc"; }
tg_ask() { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_ask: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="${1:-Требуется подтверждение}" >/dev/null; die "tg_ask: ожидание ответа через getUpdates — не реализовано (заглушка)"; }
log()  { cecho sB " 📋 INFO: [$me_name] - $*."; }
warn() { cprintf sY " ⚡ WARN:" >&2; cprintf sW " [$me_name] - $*." >&2; printf '\n' >&2; }
err()  { cprintf R  " ⚫ ERROR:" >&2; cprintf sW " [$me_name] - $*!" >&2; printf '\n' >&2; }
die()  { cprintf sR " ❌ CRITICAL: [$me_name] - $*!" >&2; printf '\n' >&2; exit 1; }
prompt_yn() { local d="${2,,}"; [ "$d" = "y" ] && cprintf sW "$1 [Y/n]: " || cprintf sW "$1 [y/N]: "; }

ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }
overlay_cmd() { local fork="$1"; shift; [ "$1" = "--" ] && shift; local out rc v msg; out="$("$@")"; rc=$?; RC=$rc; OUT="$out"; if [ "$fork" = "--" ]; then if [ "$rc" -eq 0 ] && [[ "$out" =~ (${DEF_OK_RE}) ]]; then v=0; msg="$out"; elif [ "$rc" -eq 0 ] && [ -z "$out" ]; then v=0; msg="успех без вывода"; elif [[ "$out" =~ (${DEF_FAIL_RE}) ]] || [ "$rc" -ne 0 ]; then v=1; msg="$out"; else [ "$dbg" -eq 1 ] && answer_box "Неожиданный вывод: ${out:-пусто}"; [ "${TG_NOTIFY:-0}" = 1 ] && tg_notify "${me_name}: неожиданный вывод: ${out:-пусто}"; v=1; msg=""; fi; [ "$v" -eq 0 ]; ok "$msg"; return "$v"; fi; [[ "$(declare -p "$fork" 2>/dev/null)" == "declare -A"* ]] || die "overlay_cmd: '$fork' — не ассоциативный массив"; local tk="${fork}[true]" fk="${fork}[false]" ak="${fork}[answer]"; local ok_re="${!tk}" fail_re="${!fk}" ans_re="${!ak}"; if [ "$rc" -eq 0 ] && [ -n "$ok_re" ] && [[ "$out" =~ ($ok_re) ]]; then v=0; elif [ -n "$fail_re" ] && [[ "$out" =~ ($fail_re) ]]; then v=1; elif [ "$rc" -ne 0 ]; then v=1; else v=2; fi; return "$v"; }
input_cmd()   { [ "$dbg" -eq 1 ] && cmd "${@:3}"; overlay_cmd "$@"; }
run_cmd()     { [ "$dbg" -eq 1 ] && cmd "$@"; "$@"; }

confirm() { local a; [ "${AUTO_MODE:-0}" = "1" ] && { log "Автоподтверждение: -y"; return 0; }; [ -t 0 ] || [ -t 1 ] || die "Нет интерактивного терминала — используйте -y"; read -r -p "$(prompt_yn "${1:-Уверены?}" "${2:-n}")" a < /dev/tty || die "Поток ввода закрыт — используйте -y"; a="${a:-${2:-n}}"; case "${a,,}" in y|yes) return 0;; *) warn "Отменено пользователем"; exit 0;; esac; }

ctl_usage() { sed -n '4,21p' "${SELF}" | sed 's/^# \{0,1\}//'; }
#ctl_usage() { sed -n '/#-> HELP-CTL:/,/#-> END-CTL:' "${SELF}" | sed '1d;s/^# \{0,1\}//'; }

sysctl_cmd() {
    [ $# -gt 0 ] || { err "Пустые аргументы"; ctl_usage; exit 2; }
    case $1 in
        -e |enable)        run_cmd $systemctl_exec enable $SERVICE ;;
        -d |disable)       run_cmd $systemctl_exec disable $SERVICE ;;
        -en|enable-now)    run_cmd $systemctl_exec enable --now $SERVICE ;;
        -dn|disable-now)   run_cmd $systemctl_exec disable --now $SERVICE ;;
        -dr|daemon-rl)     run_cmd $systemctl_exec daemon-reload ;;
        -s |start)         run_cmd $systemctl_exec start $SERVICE ;;
        -k |stop)          run_cmd $systemctl_exec stop $SERVICE ;;
        -r |restart)       run_cmd $systemctl_exec restart $SERVICE ;;
        -rl|reload)        run_cmd $systemctl_exec reload $SERVICE ;;
        -st|status)        run_cmd $systemctl_exec status $SERVICE ;;   # сырой вывод, краски systemctl сохранены
        -j |journ)         run_cmd journalctl -xeu $SERVICE ;;
        -h |--help)        ctl_usage ;;
          *) { ctl_usage; die "Неизвестный аргумент '$1'"; } ;;
    esac
}

_cmd() {
#    if [ "${me_name}" != "install-nmcmd.sh" ] && ([ "$1" = "-h" ] || [ "$1" = "--help" ]); then usage; exit 0; fi
    [ "$1" = "--version" ] && { echo "${PROGRAM} ${VERSION}"; exit 0; }
    case "${me_name}" in
#        nmcmd)             run_cmd "$cli_exec" "$@" ;;
#        nmimport) [ $# -lt 2 ] && { err "nmimport требует <тип> <файл>"; usage; exit 2; }; input_cmd -- "$cli_exec" con import type "$1" file "$2" ;;
#        nmexport)          [ $# -eq 0 ] && { err "nmexport требует <имя-соединения>"; usage; exit 2; }; run_cmd "$cli_exec" con export "$1" ;;
#        nmup)              [ $# -eq 0 ] && { err "nmup требует <имя-соединения>"; usage; exit 2; }; input_cmd -- "$cli_exec" con up "$1" ;;
#        nmdown)            [ $# -eq 0 ] && { err "nmdown требует <имя-соединения>"; usage; exit 2; }; confirm "Опустить соединение '$1'?" "y" && input_cmd -- "$cli_exec" con down "$1" ;;
#        nmreload)          [ $# -eq 0 ] && { err "nmreload требует <имя-соединения>"; usage; exit 2; }; input_cmd -- "$cli_exec" con reload "$1" ;;
#        nmdel)             [ $# -eq 0 ] && { err "nmdel требует <имя-соединения>"; usage; exit 2; }; confirm "Удалить соединение '$1'?" "y" && input_cmd -- "$cli_exec" con delete "$1" ;;
#        nmls)              run_cmd "$cli_exec" con show "$@" ;;
#        nmshow)            [ $# -eq 0 ] && { err "nmshow требует <имя-соединения>"; usage; exit 2; }; run_cmd "$cli_exec" con show "$1" ;;
#        nmget)             [ $# -lt 2 ] && { err "nmget требует <свойство> <имя-соединения>"; usage; exit 2; }; run_cmd "$cli_exec" -g "$1" con show "$2" ;;
#        nmmod)             [ $# -lt 2 ] && { err "nmmod требует <имя> <изменения...>"; usage; exit 2; }; input_cmd -- "$cli_exec" con modify "$@" ;;
        syctl)             sysctl_cmd "$@" ;;
#        install-nmcmd.sh)  cmd_install "$@" ;;
#        *) { ctl_usage; die "Нечего запускать"; } ;; # run_cmd "$cli_exec" "$@" ||
    esac
}

sysctl_cmd "$@"
