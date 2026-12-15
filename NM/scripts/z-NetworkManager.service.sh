#!/usr/bin/env bash

### Цвета:
##########
. /root/.bash_colors

set -o pipefail

### Переменные:
###############
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
cur_dir=${SELF%/*}
dir_name=${cur_dir##*/}
me_ext=$(basename "$0")
me="${me_ext%.*}"
#-> Имя сервиса без того, что до "-", если есть
SERVICE="$(echo "$me" | cut -d'-' -f2)"
STOP_START="N"

dbg=1

dbg_cmd() { printf '\033[1;1m%s\033[0m\n' "[#] $*" >&2; "$@"; }
color_cmd() { local cmd="$*"; { out=$($cmd); exit_code=$?; } && printf '\033[1;32m%s\033[0m\n' "$out" || { printf '\033[1;31m%s\033[0m\n' "$out"; exit "$exit_code"; }; }
die() { printf '\033[1;31m%s\033[0m\n' "$me: $*" >&2; exit 1; }

systemctl_cmd() {
    [[ "$dbg" = 0 ]] > /dev/null 2>&1 && color_cmd systemctl "$@" || dbg_cmd systemctl "$@"
}

### Flags:
##########
ENABLE=""; DISABLE=""; ENABLE_NOW=""; DISABLE_NOW=""; START=""; STOP=""; RESTART=""; STATUS=""; HELP=0;

### Обработка аргументов:
#########################
NO_ARGS=0; COMMAND=""; ARGS=""; HELP_EXIT_RC=0; # C1: 0 = явный help (exit 0); ставится в 1 для ошибок использования
let $# || { NO_ARGS=1; HELP=1; }
while [[ $# -gt 0 ]]; do
    case $1 in
        -e|enable)          ENABLE=1 ;;
        -d|disable)         DISABLE=1 ;;
        -en|enable-now)     ENABLE_NOW=1 ;;
        -dn|disable-now)    DISABLE_NOW=1 ;;
        -s|start)           START=1 ;;
        -k|stop)            STOP=1 ;;
        -r|restart)         RESTART=1 ;;
        -rl|reload)         COMMAND=$RELOAD_CMD; ARGS=$RELOAD_ARGS; break ;;
        -st|status)         STATUS=1 ;;
        -cc|chk_conf)       COMMAND=$CHK_CONF_CMD; ARGS=$CHK_CONF_ARGS; break ;;
        -j|journ)           COMMAND="journalctl"; HELP_EXIT_RC=0; ARGS="-xeu ${SERVICE}.service"; break ;;
        -h|--help)          COMMAND="help"; HELP_EXIT_RC=0; break ;;
        *) echo -e "\n ${bred}Неизвестный аргумент: ${byellow}$1${bred}!${nc}" >&2; COMMAND="help"; HELP_EXIT_RC=1;;
    esac
    shift
done

### Проверка переменных:
########################
#cur_dir=$(pwd) #cur_dir=$(cd "$(dirname "$0")" || exit && pwd) 

run_cmd() {
    if [ "$ARGS" = "restart" ] && [ "$STOP_START" = "Y" ]; then
        echo -e "${bnc} systemctl${bgreen} stop ${bnc}${SERVICE}${nc}"
        systemctl stop ${SERVICE}
        echo -e "${bnc} systemctl${bgreen} start ${bnc}${SERVICE}${nc}"
        systemctl start ${SERVICE}
    else
        echo -e "${bnc} systemctl${bgreen} $ARGS ${bnc}${SERVICE}${nc}"
        systemctl ${ARGS} ${SERVICE}
    fi
echo
}

show_help() {
    cecho Ws "  Управление службой "; cecho Ys "${SERVICE}\n";
    cecho Ws "┌──────────────────────────────────────────────────────────────────┐\n"
    cecho Ws "│          Использование: sudo bash $me_ext ["; cecho Ys "ОПЦИИ"; cecho Ws "]    │\n"
    cecho Ws "├──────────────────────────────────────────────────────────────────┤\n"
    cecho Ws "│ ${byellow}Опции${bnc}:                                                           │\n"
    cecho Ws "│   ${byellow}-e${bnc}, ${byellow}enable${bnc}            Включить службу                          │\n"
    cecho Ws "│   ${byellow}-d${bnc}, ${byellow}disable${bnc}           Выключить службу                         │\n"
    cecho Ws "│   ${byellow}-en${bnc}, ${byellow}enable-now${bnc}       Включить службу немедленно с остановкой  │\n"
    cecho Ws "│   ${byellow}-dn${bnc}, ${byellow}disable-now${bnc}      Выключить службу немедленно с остановкой │\n"
    cecho Ws "│   ${byellow}-s${bnc}, ${byellow}start${bnc}             Запустить                                │\n"
    cecho Ws "│   ${byellow}-k${bnc}, ${byellow}stop${bnc}              Остановить                               │\n"
    cecho Ws "│   ${byellow}-r${bnc}, ${byellow}restart${bnc}           Перезапустить                            │\n"
    cecho Ws "│   ${byellow}-rl${bnc}, ${byellow}reload${bnc}           Перечитать конфиги                       │\n"
    cecho Ws "│   ${byellow}-st${bnc}, ${byellow}status${bnc}           Показать статус службы                   │\n"
    cecho Ws "│   ${byellow}-cc${bnc}, ${byellow}chk_conf${bnc}         Проверить конфиги офлайн                 │\n"
    cecho Ws "│   ${byellow}-j${bnc}, ${byellow}journ${bnc}             Показать journalctl службы               │\n"
    cecho Ws "│   ${byellow}-h${bnc}, ${byellow}--help${bnc}            Показать эту справку и выйти             │\n"
    cecho Ws "│                                                                  │\n"
    cecho Ws "└──────────────────────────────────────────────────────────────────┘\n"
    # Явный --help завершается с 0; неизвестный аргумент - с 1 (ложный успех в CI).
    exit "${EXIT_RC:-0}"
}
### Основная логика:
####################
echo -e ${nc}
if [[ "$ENABLE" -eq 1 ]]; then      COMMAND="run_cmd"; ARGS="enable"; fi
if [[ "$DISABLE" -eq 1 ]]; then     COMMAND="run_cmd"; ARGS="disable"; fi
if [[ "$ENABLE_NOW" -eq 1 ]]; then  COMMAND="run_cmd"; ARGS="enable --now"; fi
if [[ "$DISABLE_NOW" -eq 1 ]]; then COMMAND="run_cmd"; ARGS="disable --now"; fi
if [[ "$START" -eq 1 ]]; then       COMMAND="run_cmd"; ARGS="start"; fi
if [[ "$STOP" -eq 1 ]]; then        COMMAND="run_cmd"; ARGS="stop"; fi
if [[ "$RESTART" -eq 1 ]]; then     COMMAND="run_cmd"; ARGS="restart"; fi
if [[ "$STATUS" -eq 1 ]]; then      COMMAND="run_cmd"; ARGS="status"; fi
#if [[ "$HELP" -eq 1 ]]; then        COMMAND="help"; fi

if [[ "$NO_ARGS" -eq 1 ]]; then echo -e " ${bred}Пустые аргументы [${byellow}ОПЦИИ${bred}]! ${bnc}\n${nc}"; COMMAND="help"; fi
if [[ "$COMMAND" == "help" ]]; then show_help "$HELP_EXIT_RC"; exit $HELP_EXIT_RC; fi
if [[ -z "$COMMAND" ]]; then show_help; else $COMMAND $ARGS; fi
