#!/usr/bin/env bash

#### fwcmd — помощник с командами firewalld
###########################################
#-> Пути по умолчанию:
#    ------------------
#    Сам скрипт..."/usr/local/bin/fwcmd"
#    Окружение...."/etc/firewalld/tools/.fwcmd-env" — общие функции и переменные;
#                 путь переопределяется переменной FWCMD_ENV.
#    Симлинки....."/usr/local/bin/fwreload"  (флаг -f|--full → complete-reload)
#                 "/usr/local/bin/fwperm"
#                 "/usr/local/bin/fwdirect"
#                 "/usr/local/bin/fwchk"
#                 "/usr/local/bin/fwctl"
#                 "/usr/local/bin/fwpanic"
#                 "/usr/local/bin/fwport"
#                 "/usr/local/bin/fwservice"
#                 "/usr/local/bin/fwiface"
#                 "/usr/local/bin/fwzone"
#                 "/usr/local/bin/fwnet"
#                 "/usr/local/bin/fwstate"
#                 "/usr/local/bin/fwrich"
#                 "/usr/local/bin/fwmss"
#                 "/usr/local/bin/fwipset"
#                 "/usr/local/bin/fwresolv"
#
#-> INSTALL-ONLY BEGIN
#-> Установка:
#    ----------
#    $(mktemp -d -t install-fwcmd-XXXXXX)
#    Сохранить/переименовать в "install-fwcmd.sh" и запустить.
#    (После подтверждения будет установлен рабочий fwcmd со всеми симлинками
#     в /usr/local/bin; общие функции при установке выносятся в ".fwcmd-env",
#     а ENV- и установочные секции из рабочего fwcmd вырезаются.)
#-> или:
#    "install-fwcmd.sh 1" — неинтерактивный режим, автоподтверждение (1 — да, 0 — нет).
#    "install-fwcmd.sh [0|1] ~/bin" — каталог, если он в PATH.
#-> INSTALL-ONLY END
#
#-> Проверка:
#    ---------
#    "fwcmd --version"...Должен вернуть номер версии
#    "fwreload"..........Должен ответить "success"
#    "fwreload -f".......Полный reload: пересоздаёт также ICMP-типы
#
#-> Использование:
#    --------------
#    Сам скрипт один; при установке создаёт симлинки на самого себя.
#    Имя симлинка — команда при запуске. Отсюда:
#    `fwcmd`........................`firewall-cmd` — любые аргументы; ответ — от самого firewall-cmd.
#    `fwreload`.....................`firewall-cmd --reload`. Аргументы не требуются; `-f|--full` → `--complete-reload`.
#    `fwperm`.......................`firewall-cmd --permanent` — добавит/удалит правило постоянно; любые аргументы.
#    `fwdirect`.....................`firewall-cmd --permanent --direct` — direct-правило постоянно; любые аргументы.
#    `fwchk`........................`firewall-offline-cmd --check-config` — проверка конфигурации без применения.
#    `fwctl`........................`systemctl [команда] firewalld` — управление службой (справка: fwctl -h).
#    `fwpanic`......................Panic-режим. В терминале — свитчер: каждый запуск переключает on↔off.
#                                   Без терминала — только состояние: rc=0 включён, rc=1 выключен (для скриптов/cron).
#                                   Явно: `fwpanic --on|--off|--query`.
#    `fwport`.......................`fwport <порт[/tcp|/udp]>` — сухой поиск порта: порты зон, сервисов, rich, direct.
#                                   stdout — машиночитаемые строки "zone=... mode=... type=..."; rc=0 — найдено.
#    `fwservice`....................`fwservice <имя>` — сухой поиск сервиса по всем зонам (runtime+permanent).
#
#-> Точечные запросы (сухие: значение в stdout, rc — вердикт):
#    `fwiface <iface> [поле]`...... Свойства интерфейса.
#                                   Поля: zone (зона: rt или perm) | zone_rt | zone_perm | zone_nm
#                                         controller | conn | masq_rt | masq_perm | masq | all (по умолчанию).
#                                   rc: 0 — есть значение/чисто, 1 — пусто (не в зоне, NAT off),
#                                       2 — не определить (нет интерфейса, неизвестное поле).
#                                   Примеры:
#                                     z=$(fwiface eth0 zone)          # зона или пусто
#                                     fwiface eth0 masq               # rt=yes perm=no
#                                     fwiface eth0 controller         # NetworkManager | other
#    `fwzone <zone> [поле]`........ Свойства зоны (runtime; флаг --perm — permanent).
#                                   Поля: nat|masq (yes/no) | target | description | interfaces | sources |
#                                         services | ports | rich | policies | all (по умолчанию).
#                                   rc: 0 — есть данные/yes, 1 — пусто/no, 2 — ошибка.
#                                   Примеры:
#                                     fwzone internal nat          # yes/no
#                                     fwzone internal interfaces   # построчно, для for/grep
#                                     fwzone --perm internal nat
#-> Списки выводятся построчно (одна строка = один элемент) — работают в конвейерах:
#                                     for i in $(fwzone internal interfaces); do ...
#-> Полные выводы (fwstate):
#    `fwstate state`................ Состояние службы (running/not running).
#    `fwstate panic`................ Panic-режим: on/off.
#    `fwstate default`.............. Зона по умолчанию.
#    `fwstate lst_zones`............ Все зоны.
#    `fwstate act_zones`............ Активные зоны с привязками (интерфейсы/источники).
#    `fwstate zone <имя>`........... Всё по зоне (info-zone).
#    `fwstate lst_policies`......... Все политики (permanent).
#    `fwstate policy <имя>`......... Всё по политике.
#    `fwstate direct`............... Direct-правила (permanent).
#    `fwstate iface <имя>`.......... Всё по интерфейсу: контроллер, зоны (rt/perm/NM), NAT.
#    `fwstate summary`.............. Сводка по хосту: state, panic, зоны, дефолтный интерфейс, NAT.
#
#    `fwnet`......`fwnet <ip|подсеть>` — сухой поиск источника: sources зон, rich, sources политик.
#    `fwrich`........Rich rules: `fwrich --add|--remove "<rule>" [зона]`; `--list [зона]`; `--check "<rule>" [зона]`.
#                    По умолчанию — permanent; флаг `--runtime` — только runtime.
#    `fwmss`.........MSS-clamp: `fwmss [зона] [MSS]` (MSS пуст → pmtu/авто); `fwmss --del [зона]` — удалить.
#                    Зона по умолчанию — из контекста: зона интерфейса с дефолтным маршрутом.
#    `[команда] [-h|--help]` — справка по fwcmd.
#
#-> Наборы и домены:
#    ---------------
#    `fwipset`.....................Работа с ipset-наборами firewalld.
#                                   new|del <набор> [--type=hash:ip|hash:net] [--maxelem=N] [--family=inet|inet6];
#                                   <набор> list|count|check|add|remove|addfile|removefile|sync <арг> [--rt|--perm|--both].
#                                   Режимы записи: --rt (по умолчанию, только runtime) | --perm (permanent) | --both (оба).
#                                   sync — диф-синхронизация содержимого из файла в ОБОИХ режимах (anti-ghost):
#                                   лишнее в наборе удаляется, недостающее добавляется; файл — источник истины.
#                                   Примеры:
#                                     fwipset new wl_v4 --type=hash:net --maxelem=65536
#                                     fwipset fw-blacklist add 203.0.113.9 --both    # готовый вызов для action fail2ban
#                                     fwipset wl_v4 sync /etc/firewalld/tools/whitelist.txt
#    `fwresolv`....................Резолв доменов в адреса (основа списков по доменам).
#                                   fwresolv <домен> [v4|v6|both] — адреса в stdout (сухой вывод);
#                                   fwresolv file <файл> [fam] — адреса всех доменов из файла (уникальные);
#                                   fwresolv sync <файл> <ipset> — резолв всех доменов файла и диф-заливка в набор
#                                   по family набора (v4-набору — ahostsv4, v6-набору — ahostsv6).
#                                   Если ни один домен не разрешился — набор не трогается.
#                                   Кэш: CACHE_DIR (/var/cache/fwcmd), TTL — RESOLV_TTL (сек; 0 — без кэша).
#                                   Примеры:
#                                     fwresolv ya.ru v4
#                                     fwresolv sync /etc/firewalld/tools/ru-allow.txt wl_v4
#
#-> Управление службой:
#     - `fwctl [аргумент]`
#    Аргументы:
#     ----------
#     -e |enable.........Включить службу.
#     -d |disable........Выключить службу.
#     -en|enable-now.....Включить службу немедленно.
#     -dn|disable-now....Выключить службу немедленно.
#     -s |start..........Запустить службу.
#     -k |stop...........Остановить службу.
#     -r |restart........Перезапустить службу.
#     -rl|reload.........Перечитать и применить конфиги.
#     -st|status.........Показать статус службы.
#     -cc|chk_conf.......Проверить конфиги без применения (оффлайн).
#     -j |journ..........Показать журнал службы.
#     -h |--help.........Эта справка.
#
#-> Контекст (доступно каждой функции):
#    ctx_def_iface, ctx_def_subnet, ctx_zone, ctx_hour — интерфейс с дефолтным
#    маршрутом, его подсеть, зона интерфейса, час суток. Подставляются как
#    значения по умолчанию там, где пользователь не указал своё; пригодны и для
#    cron-сценариев (например, fwmss по расписанию в зависимости от времени).
#
#-> END-OF-HELP

set -o pipefail

### Загрузка общего окружения (.fwcmd-env)
###########################################
#-> Общие функции и переменные вынесены в отдельный файл окружения;
#   установщик при инсталляции генерирует его из собственного ENV-блока (см. ниже).
#   Путь переопределяется переменной FWCMD_ENV — так файл окружения доступен
#   и другим скриптам (fail2ban-хелпер, белые списки и т.д.).
FWCMD_ENV="${FWCMD_ENV:-/etc/firewalld/tools/.fwcmd-env}"
[ -r "$FWCMD_ENV" ] && . "$FWCMD_ENV"

#-> ENV-блок: общие функции и переменные. При установке всё между маркерами
#-> выносится в .fwcmd-env, из рабочего fwcmd — вырезается.
#-> ENV-FILE BEGIN

### Colors:
###########
_c() { [ $# == 0 ] && printf "\e[0m" || printf "$1" | sed 's/\(.\)/\1;/g;s/\([SDIUFNHT]\)/2\1/g;s/\([KRGYBMCW]\)/3\1/g;s/\([krgybmcw]\)/4\1/g;y/SDIUFNHTsdiufnhtKRGYBMCWkrgybmcw/12345789123457890123456701234567/;s/^\(.*\);$/\\e[\1m/g'; }
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cecho() { printf "$(_c "$1")%b\033[0m\n" "$2"; }; ok_color() { cecho Gs "$*"; }; err_color() { cecho Rs "$*"; }; else cecho() { printf '%b\n' "$2"; }; ok_color() { echo "$*"; }; err_color() { echo "$*"; }; fi
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cprintf() { printf "$(_c "$1")%b\033[0m" "$2"; }; else cprintf() { printf '%b' "$2"; }; fi

#-> Static vars (общие):
# Выводить отладочные сообщения
dbg=1
# Ожидание ответа на подтверждение (confirm_timeout), сек
WAIT_TIME=30
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|error|fail|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

fw_exec="firewall-cmd"
chk_cmd="firewall-offline-cmd"
chk_args="--check-config"

#-> Резолв: кэш и TTL (сек; 0 — без кэша)
CACHE_DIR="/var/cache/fwcmd"
RESOLV_TTL=3600

fw_service="firewalld.service"
fwctl_exec="systemctl"

#-> Telegram bot vars:
TG_NOTIFY=0
#TG_CONFIG="/etc/awg-bot.conf"

LINE='━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━'
hdr() { cecho sB ${LINE}; cecho sW "  $*"; cecho sB ${LINE}; }
ok_box() { cecho sG ${LINE}; cecho sW "  $*"; cecho sG ${LINE}; }
cmd() { cecho sY "[✨]#: $(printf '%q ' "$@")" >&2; }
answer_box() { cecho sM ${LINE}; cprintf sW " ["; cprintf sY "⚡"; cecho sW "] $*"; cecho sM ${LINE}; }
ok() { local rc="$?" m="${1:-}"; [ -z "$m" ] && m="rc=${rc}"; [ "$rc" -eq 0 ] && ok_color " √ $m" || err_color " ✘ $m"; return "$rc"; }
log()  { cprintf sW " 📋"; cprintf sB " INFO:"; cprintf sW "["; cprintf sM "$PROGRAM"; cecho sW "] - $*."; }
warn() { cprintf sY " ⚡ WARN:" >&2; cprintf sW " ["; cprintf sM "$PROGRAM"; cprintf sW "] - $*." >&2; printf '\n' >&2; }
err()  { cprintf sR " ⚫ ERROR:" >&2; cprintf sW " ["; cprintf sM "$PROGRAM"; cprintf sW "] - $*!" >&2; printf '\n' >&2; }
die()  { cprintf sR " ❌ CRITICAL:"; cprintf sW "["; cprintf sM "$PROGRAM"; cprintf sW "] - $*!" >&2; printf '\n' >&2; exit 1; }
prompt_yn() { local s="[y/N/q]"; [ "${2,,}" = "y" ] && s="[Y/n/q]"; cprintf sW "$1 $s: "; }

#-> Человекочитаемое резюме для сухих проверок — только в stderr, чтобы stdout оставался данными.
cok()  { cprintf sG " √ $*" >&2; printf '\n' >&2; }
cbad() { cprintf sY " ✘ $*" >&2; printf '\n' >&2; }

#-> Агенту: tg_notify — одиночный sendMessage в чат ADMIN_ID из awg-bot.conf.
#   Молчать нельзя: die — нечитаемая конфа проявится на первом же уведомлении молчанием.
tg_notify() { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_notify: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="$*" >/dev/null; }
tg_ask()    { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_ask: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="${1:-Требуется подтверждение}" >/dev/null; die "tg_ask: ожидание ответа через getUpdates — не реализовано (заглушка)"; }

ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }

#-> Агенту: confirm — контракт: 0 = да, 1 = нет, "q"/"quit" = чистый выход из скрипта (exit 0).
#   НЕ exit ни при каком отказе (кроме q). AUTO=1 проходит насквозь. Пустой Enter = дефолт; нет tty = die.
confirm() {
  local a d="${2:-n}"
  [ "${AUTO:-0}" = "1" ] && { log "Автоподтверждение (-y/AUTO)"; return 0; }
  [ -t 0 ] && [ -t 1 ] || die "Нет интерактивного терминала — используйте -y"
  read -r -p "$(prompt_yn "${1:-Уверены?}" "$d")" a < /dev/tty || die "Поток ввода закрыт — используйте -y"
  a="${a:-$d}"
  case "${a,,}" in
    q|quit) warn "Выход"; cprintf sW " 🔚 Очередь не применена.\n" >&2; exit 0 ;;
    y|yes) return 0 ;;
    *) warn "Отменено пользователем"; return 1 ;;
  esac
}

#-> confirm_timeout — то же подтверждение, но с ожиданием не дольше WAIT_TIME (сек).
#   Контракт как у confirm (0 = да, 1 = нет), но: таймаут/нет ответа/нет терминала — НЕ die,
#   а спокойный rc=1 (безопасный дефолт: вызывающий решает, что делать с отказом).
confirm_timeout() {
  local q="${1:-Продолжить?}" d="${2:-n}" a=""
  [ -t 0 ] || { warn "Нет терминала — по умолчанию: нет"; return 1; }
  read -r -t "${WAIT_TIME:-30}" -p "$(prompt_yn "$q" "$d")" a < /dev/tty || { warn "Нет ответа за ${WAIT_TIME:-30}s — по умолчанию: нет"; return 1; }
  a="${a:-$d}"
  case "${a,,}" in
    y|yes) return 0 ;;
    q|quit) warn "Выход"; exit 0 ;;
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

### Контекст: общий фон, доступный каждой функции.
################################################################################
ctx_def_iface()  { ip -o route show default 2>/dev/null | head -n1 | awk '{print $5}'; }
ctx_def_subnet() { local i="${1:-$(ctx_def_iface)}"; [ -n "$i" ] && ip -4 -o addr show dev "$i" scope global 2>/dev/null | head -n1 | awk '{print $4}'; return 0; }
ctx_zone() {
  local i z
  i="$(ctx_def_iface)"
  [ -n "$i" ] && z="$($fw_exec --get-zone-of-interface="$i" 2>/dev/null)"
  echo "${z:-$($fw_exec --get-default-zone 2>/dev/null)}"
}
ctx_hour() { date +%H; }

#-> ENV-FILE END

#-> Рабочий скрипт без ENV-блока: без файла окружения ехать не на чем.
declare -F overlay_cmd >/dev/null 2>&1 || {
    printf 'fwcmd: не найден файл окружения %s — запустите установщик (install-fwcmd.sh)\n' "$FWCMD_ENV" >&2
    exit 1
}

#-> Dynamic vars:
SELF="$(readlink -f "${BASH_SOURCE[0]:-$0}")"
SELF_DIR="$(dirname "${SELF}")"
PARENT_DIR="$(dirname "${SELF_DIR}")"

ME_SELF="${SELF##*/}"
ME_CLEAN="${ME_SELF%.*}"

me_name="${0##*/}"
PROGRAM="${me_name%.*}"
ARGS=( "$@" )

#-> Static vars:
VERSION="v0.3.1"
AUTO=0

BIN_DIR="/usr/local/bin"
SYMLINKS=( "fwreload" "fwperm" "fwdirect" "fwchk" "fwctl" "fwpanic" "fwport" "fwservice" "fwiface" "fwzone" "fwstate" "fwnet" "fwrich" "fwmss" "fwipset" "fwresolv" )

[ "${TG_NOTIFY:-1}" = 1 ] && [ -r "${TG_CONFIG:-/etc/awg-bot.conf}" ] && . "${TG_CONFIG:-/etc/awg-bot.conf}"

### Справки (маркеры вместо номеров строк — шапку можно двигать как угодно)
###############################################################################
usage()         { sed -n '/^#-> Использование:/,/^#-> Управление службой:/p' "$SELF" | sed 's/^# \{0,1\}//'; }
install_usage() { sed -n '/^#-> Установка:/,/^#-> Проверка:/p' "$SELF" | sed 's/^# \{0,1\}//'; }
ctl_usage()     { sed -n '/^#-> Управление службой:/,/^#-> Контекст:/p' "$SELF" | sed 's/^# \{0,1\}//'; }

### fwctl — управление службой
###############################
fwctl_cmd() {
    [ $# -gt 0 ] || { err "Пустые аргументы"; ctl_usage; exit 2; }
    case $1 in
        -e |enable)       run_cmd $fwctl_exec enable $fw_service ;;
        -d |disable)      run_cmd $fwctl_exec disable $fw_service ;;
        -en|enable-now)   run_cmd $fwctl_exec enable --now $fw_service ;;
        -dn|disable-now)  run_cmd $fwctl_exec disable --now $fw_service ;;
        -s |start)        run_cmd $fwctl_exec start $fw_service ;;
        -k |stop)         run_cmd $fwctl_exec stop $fw_service ;;
        -r |restart)      run_cmd $fwctl_exec restart $fw_service ;;
        -rl|reload)       input_cmd -- "$fw_exec" --reload ;;
        -st|status)       run_cmd $fwctl_exec status $fw_service ;;
        -cc|chk_conf)     input_cmd -- "$chk_cmd" "$chk_args" ;;
        -j |journ)        run_cmd journalctl -xeu $fw_service ;;
        -h |--help)       ctl_usage ;;
          *) { err "Неизвестный аргумент '$1'"; ctl_usage; exit 2; } ;;
    esac
}

### fwreload — обычный и полный
#################################
fwreload_cmd() {
    case "${1:-}" in
        -f|--full|complete) log "полный reload: пересоздаёт также ICMP-типы"; input_cmd -- "$fw_exec" --complete-reload ;;
        "")                 input_cmd -- "$fw_exec" --reload ;;
        -h|--help)          cecho sW "fwreload — firewall-cmd --reload; -f|--full — complete-reload (сбрасывает и ICMP-типы)" ;;
        *)                  err "Неизвестный аргумент '$1'"; die "доступно: (без аргументов) | -f|--full" ;;
    esac
}

### fwpanic — свитчер: терминал = toggle, без терминала = только состояние
###########################################################################
fwpanic_cmd() {
    case "${1:-}" in
        --on)    input_cmd -- "$fw_exec" --panic-on ;;
        --off)   input_cmd -- "$fw_exec" --panic-off ;;
        --query) "$fw_exec" --query-panic ;;
        "")
            if [ -t 1 ]; then
                if "$fw_exec" --query-panic >/dev/null 2>&1; then
                    ok_color " 🔥 Panic: ON → выключаю"; input_cmd -- "$fw_exec" --panic-off
                else
                    ok_color " 🔒 Panic: OFF → включаю"; input_cmd -- "$fw_exec" --panic-on
                fi
            else
                "$fw_exec" --query-panic >/dev/null 2>&1   # rc=0 — включён, rc=1 — выключен
            fi ;;
        -h|--help) cecho sW "fwpanic — в терминале: toggle on↔off; без терминала: rc=0 если panic включён; флаги: --on|--off|--query" ;;
        *) err "Неизвестный аргумент '$1'"; die "использование: fwpanic [--on|--off|--query]" ;;
    esac
}

### fwperm / fwdirect — постоянные правила
###########################################
fwperm_cmd() {
    [ $# -eq 0 ] && { err "fwperm требует аргументов"; usage; exit 2; }
    declare -A RESP=([true]="success" [false]="error|fail" [answer]="")
    input_cmd RESP -- "$fw_exec" --permanent "$@"
    local rc=$?; unset RESP; return "$rc"
}
fwdirect_cmd() {
    [ $# -eq 0 ] && { err "fwdirect требует аргументов"; usage; exit 2; }
    declare -A RESP=([true]="success" [false]="error|fail" [answer]="")
    input_cmd RESP -- "$fw_exec" --permanent --direct "$@"
    local rc=$?; unset RESP; return "$rc"
}

### Сухие проверки: stdout = данные, rc = 0/1. Человекочитаемое резюме — в stderr.
###################################################################################
# fwport <порт> — зоны (порты, сервисы, rich) + direct-порты, runtime+permanent
fwport_cmd() {
    local port="${1:-}"
    [ -n "$port" ] || die "fwport: укажите порт, например 8080 или 8080/tcp"
    local found=1 mode m z svc fam
    for mode in "" "--permanent"; do
        [ -n "$mode" ] && m="permanent" || m="runtime"
        for z in $($fw_exec $mode --get-zones 2>/dev/null); do
            $fw_exec $mode --zone="$z" --list-ports 2>/dev/null | grep -qw "$port" && { echo "zone=$z mode=$m type=port"; found=0; }
            for svc in $($fw_exec $mode --zone="$z" --list-services 2>/dev/null); do
                $fw_exec $mode --service="$svc" --get-ports 2>/dev/null | grep -qw "$port" && { echo "zone=$z mode=$m type=service:$svc"; found=0; }
            done
            $fw_exec $mode --zone="$z" --list-rich-rules 2>/dev/null | grep -qw "$port" && { echo "zone=$z mode=$m type=rich"; found=0; }
        done
        for fam in ipv4 ipv6; do
            $fw_exec $mode --direct --get-ports "$fam" 2>/dev/null | grep -qw "$port" && { echo "direct mode=$m family=$fam type=direct_port"; found=0; }
        done
    done
    return "$found"
}

# fwservice <имя> — в каких зонах используется сервис, runtime+permanent
fwservice_cmd() {
    local svc="${1:-}"
    [ -n "$svc" ] || die "fwservice: укажите имя сервиса"
    local found=1 mode m z
    for mode in "" "--permanent"; do
        [ -n "$mode" ] && m="permanent" || m="runtime"
        for z in $($fw_exec $mode --get-zones 2>/dev/null); do
            $fw_exec $mode --zone="$z" --list-services 2>/dev/null | grep -qw "$svc" && { echo "zone=$z mode=$m type=service"; found=0; }
        done
    done
    return "$found"
}

#-> Утилита: точечный запрос — значение в stdout или пусто; rc: 0 есть значение, 1 пусто/нет.
q_val() { local v="$1"; if [ -n "$v" ] && [ "$v" != "--" ] && [ "$v" != "none" ]; then echo "$v"; return 0; else return 1; fi; }

### fwiface <iface> [поле] — запрос свойств интерфейса.
#   Поля: zone|zone_rt|zone_perm|zone_nm|controller|conn|masq_rt|masq_perm|all (по умолчанию all).
#   Точечный запрос: одно значение в stdout (для конвейера/переменной).
#   all: машиночитаемые строки key=value. Человеческое — в stderr.
fwiface_cmd() {
    local iface="${1:-}" field="${2:-all}"
    [ "$iface" = "-h" ] || [ "$iface" = "--help" ] && { cecho sW "fwiface <iface> [zone|zone_rt|zone_perm|zone_nm|controller|conn|masq_rt|masq_perm|all] — свойства интерфейса"; return 0; }
    [ -n "$iface" ] || iface="$(ctx_def_iface)"
    [ -n "$iface" ] || { err "fwiface: не определить интерфейс — укажите явно"; return 2; }
    local rt_zone="" perm_zone="" conn="" conn_zone="" controller="other" masq_rt="no" masq_perm="no" z
    rt_zone="$($fw_exec --get-zone-of-interface="$iface" 2>/dev/null)"
    perm_zone="$(fwperm --get-zone-of-interface="$iface" 2>/dev/null)"
    conn="$(nmcmd -g GENERAL.CONNECTION device show "$iface" 2>/dev/null | head -n1)"
    if [ -n "$conn" ] && [ "$conn" != "--" ]; then
        controller="NetworkManager"
        conn_zone="$(nmcmd -g connection.zone con show "$conn" 2>/dev/null | head -n1)"
        [ "$conn_zone" = "--" ] && conn_zone=""
    fi
    z="${rt_zone:-$perm_zone}"
    [ -n "$z" ] && {
        $fw_exec --zone="$z" --query-masquerade >/dev/null 2>&1 && masq_rt="yes"
        fwperm --zone="$z" --query-masquerade >/dev/null 2>&1 && masq_perm="yes"
    }
    case "$field" in
        zone)       q_val "${rt_zone:-$perm_zone}" ;;
        zone_rt)    q_val "$rt_zone" ;;
        zone_perm)  q_val "$perm_zone" ;;
        zone_nm)    q_val "$conn_zone" ;;
        controller) q_val "$controller" ;;
        conn)       q_val "$conn" ;;
        masq_rt)    echo "$masq_rt"; return 0 ;;
        masq_perm)  echo "$masq_perm"; return 0 ;;
        masq)       echo "rt=$masq_rt perm=$masq_perm"; return 0 ;;
        all|-)
            echo "iface=$iface"
            echo "controller=$controller"
            echo "conn=${conn:--}"
            echo "zone_rt=${rt_zone:-none}"
            echo "zone_perm=${perm_zone:-none}"
            echo "zone_nm=${conn_zone:--}"
            echo "masq_rt=$masq_rt"
            echo "masq_perm=$masq_perm"
            return 0 ;;
        -h|--help)  : ;;
        *)          err "fwiface: неизвестное поле '$field'"; cecho sW "поля: zone|zone_rt|zone_perm|zone_nm|controller|conn|masq_rt|masq_perm|all"; return 2 ;;
    esac
}

### fwzone <zone> [поле] — запрос свойств зоны.
#   Поля: nat|masq (yes/no) | interfaces|sources|services|ports|rich|target|description (списки через пробел) | all.
#   Списки — одна строка через пробел: удобно в for и grep -w. rc: 0 есть данные, 1 пусто, 2 ошибка.
fwzone_cmd() {
    local zone="${1:-}" field="${2:-all}" mode=""
    [ "$zone" = "-h" ] || [ "$zone" = "--help" ] && { cecho sW "fwzone <zone> [nat|interfaces|sources|services|ports|rich|target|description|all] — свойства зоны (runtime; флаг --perm — permanent)"; return 0; }
    case "$zone" in --perm|--permanent) mode="--permanent"; zone="${2:-}"; field="${3:-all}";; esac
    [ -n "$zone" ] || { err "fwzone: укажите зону"; return 2; }
    local val=""
    case "$field" in
        nat|masq)
            local yesno="no"
            if [ -n "$mode" ]; then fwperm --zone="$zone" --query-masquerade >/dev/null 2>&1 && yesno="yes"
            else $fw_exec --zone="$zone" --query-masquerade >/dev/null 2>&1 && yesno="yes"; fi
            echo "$yesno"; [ "$yesno" = "yes" ] && return 0 || return 1 ;;
        target)      if [ -n "$mode" ]; then fwperm --zone="$zone" --get-target 2>/dev/null; else $fw_exec --zone="$zone" --get-target 2>/dev/null; fi; return 0 ;;
        description) val="$($fw_exec $mode --zone="$zone" --get-description 2>/dev/null)" ;;
        interfaces)  val="$($fw_exec $mode --zone="$zone" --list-interfaces 2>/dev/null)" ;;
        sources)     val="$($fw_exec $mode --zone="$zone" --list-sources 2>/dev/null)" ;;
        services)    val="$($fw_exec $mode --zone="$zone" --list-services 2>/dev/null)" ;;
        ports)       val="$($fw_exec $mode --zone="$zone" --list-ports 2>/dev/null)" ;;
        rich)        val="$($fw_exec $mode --zone="$zone" --list-rich-rules 2>/dev/null)" ;;
        policies)    val="$($fw_exec --permanent --get-policies 2>/dev/null | while read -r p; do $fw_exec --permanent --policy="$p" --get-ingress-zones 2>/dev/null | grep -qw "$zone" && echo "$p"; done)" ;;
        all)         hdr "Зона $zone ${mode:+(permanent)}"; run_cmd "$fw_exec" $mode --zone="$zone" --list-all; return 0 ;;
        *)           err "fwzone: неизвестное поле '$field'"; return 2 ;;
    esac
    if [ -n "$val" ]; then echo "$val"; return 0; else return 1; fi
}

# fwnet <ip|подсеть> — sources зон, rich-правила, sources политик
fwnet_cmd() {
    local net="${1:-}"
    [ -n "$net" ] || die "fwnet: укажите IP или подсеть"
    local found=1 mode m z p
    for mode in "" "--permanent"; do
        [ -n "$mode" ] && m="permanent" || m="runtime"
        for z in $($fw_exec $mode --get-zones 2>/dev/null); do
            $fw_exec $mode --zone="$z" --list-sources 2>/dev/null | grep -qw "$net" && { echo "zone=$z mode=$m type=source"; found=0; }
            $fw_exec $mode --zone="$z" --list-rich-rules 2>/dev/null | grep -qw "$net" && { echo "zone=$z mode=$m type=rich"; found=0; }
        done
        for p in $($fw_exec $mode --get-policies 2>/dev/null); do
            $fw_exec $mode --policy="$p" --list-sources 2>/dev/null | grep -qw "$net" && { echo "policy=$p mode=$m type=policy_source"; found=0; }
        done
    done
    return "$found"
}

### fwstate — полная инфа по объектам.
#   fwstate state|default|panic                  — общее состояние
#   fwstate lst_zones|act_zones                  — все зоны / активные (с привязками)
#   fwstate zone <имя>                           — всё по зоне
#   fwstate lst_policies|policy <имя>            — политики
#   fwstate direct                               — direct-правила (permanent)
#   fwstate iface <имя>                          — всё по интерфейсу: контроллер, зоны, NAT
#   fwstate summary                              — сводка по хосту
fwstate_cmd() {
    local obj="${1:-summary}" name="${2:-}"
    case "$obj" in
        state)        run_cmd "$fw_exec" --state ;;
        panic)        cecho sW "panic: $($fw_exec --query-panic 2>/dev/null)" ;;
        default)      q_val "$($fw_exec --get-default-zone 2>/dev/null)" ;;
        lst_zones)    $fw_exec --get-zones 2>/dev/null ;;
        act_zones)    run_cmd "$fw_exec" --get-active-zones ;;
        zone)
            [ -n "$name" ] || { err "fwstate zone требует <имя>"; return 2; }
            run_cmd "$fw_exec" --info-zone="$name" ;;
        lst_policies) $fw_exec --permanent --get-policies 2>/dev/null ;;
        policy)
            [ -n "$name" ] || { err "fwstate policy требует <имя>"; return 2; }
            run_cmd "$fw_exec" --permanent --info-policy="$name" ;;
        direct)       run_cmd "$fw_exec" --permanent --direct --get-all-rules ;;
        iface)
            [ -n "$name" ] || name="$(ctx_def_iface)"
            hdr "Интерфейс $name"
            fwiface_cmd "$name" all 1>&2 2>/dev/null || true   # человеческое — в stderr дублируется хедером
            fwiface_cmd "$name" all ;;
        summary)
            local zi zz
            zi="$(ctx_def_iface)"; zz="$(fwiface_cmd "$zi" zone 2>/dev/null)"
            hdr "fwstate summary @$(hostname) $(date '+%H:%M %d.%m.%Y')"
            cecho sW " state ........$($fw_exec --state 2>/dev/null)"
            cecho sW " panic ........$($fw_exec --query-panic 2>/dev/null)"
            cecho sW " default ......$($fw_exec --get-default-zone 2>/dev/null)"
            cecho sW " def iface ....${zi:-—} (зона: ${zz:-—}, контроллер: $(fwiface_cmd "$zi" controller 2>/dev/null || echo —))"
            cecho sW " nat ..........$(fwzone_cmd "${zz:-public}" nat 2>/dev/null || echo нет)"
            cecho sW " zones ........$($fw_exec --get-zones 2>/dev/null | tr '\n' ' ')"
            cecho sW " active .......$($fw_exec --get-active-zones 2>/dev/null | grep -E '^[a-z]' | tr '\n' ' ')"
            cecho sW " policies .....$($fw_exec --permanent --get-policies 2>/dev/null | tr '\n' ' ')" ;;
        *)            err "Неизвестный объект '$obj'"; cecho sW "объекты: state|default|panic|lst_zones|act_zones|zone|lst_policies|policy|direct|iface|summary"; return 2 ;;
    esac
}

### fwrich — rich rules: add/remove/list/check; по умолчанию permanent
#######################################################################
fwrich_cmd() {
    local action="${1:-}" perm=1 zone="" rule=""
    shift 2>/dev/null
    local args=()
    while [ $# -gt 0 ]; do
        case "$1" in
            --runtime|--run) perm=0 ;;
            *) if [ -z "$rule" ]; then rule="$1"; elif [ -z "$zone" ]; then zone="$1"; else die "fwrich: лишний аргумент '$1'"; fi ;;
        esac
        shift
    done
    case "$action" in
        --add|--remove|--list|--check) ;;
        *) die "fwrich: нужно --add|--remove|--list|--check" ;;
    esac
    [ -n "$rule" ] || die "fwrich: нужен rich rule, например 'service name=ssh'"
    [ -n "$zone" ] || zone="$(ctx_zone)"
    [ -n "$zone" ] || die "fwrich: не определить зону — укажите явно"
    case "$action" in
        --add)
            if [ "$perm" = 1 ]; then fwperm --zone="$zone" --add-rich-rule="$rule"
            else input_cmd -- "$fw_exec" --zone="$zone" --add-rich-rule="$rule"; fi ;;
        --remove)
            if [ "$perm" = 1 ]; then fwperm --zone="$zone" --remove-rich-rule="$rule"
            else input_cmd -- "$fw_exec" --zone="$zone" --remove-rich-rule="$rule"; fi ;;
        --list) run_cmd "$fw_exec" --zone="$zone" --list-rich-rules ;;
        --check)
            if [ "$perm" = 1 ]; then
                $fw_exec --permanent --zone="$zone" --query-rich-rule="$rule" >/dev/null 2>&1
            else
                $fw_exec --zone="$zone" --query-rich-rule="$rule" >/dev/null 2>&1
            fi
            local rc=$?
            [ "$rc" -eq 0 ] && echo "zone=$zone rich=match rule=\"$rule\"" || echo "zone=$zone rich=no-match rule=\"$rule\""
            return "$rc" ;;
    esac
}

### fwmss — MSS-clamp: fwmss [зона] [MSS]; fwmss --del [зона]; пусто = pmtu
###########################################################################
fwmss_cmd() {
    local a1="${1:-}" a2="${2:-}" del=0 zone="" mss=""
    case "$a1" in
        -h|--help) cecho sW "fwmss [зона] [MSS] — MSS пуст = pmtu (авто); fwmss --del [зона] — удалить clamp"; return 0 ;;
        --del|--remove) del=1; zone="$a2" ;;
        "") : ;;
        *) zone="$a1"; mss="$a2" ;;
    esac
    [ -n "$zone" ] || zone="$(ctx_zone)"
    [ -n "$zone" ] || die "fwmss: не определить зону — укажите явно"
    local rule r label
    if [ "$del" = 1 ]; then
        $fw_exec --permanent --zone="$zone" --list-rich-rules 2>/dev/null | grep -i 'tcp-mss-clamp' | while IFS= read -r r; do
            fwperm --zone="$zone" --remove-rich-rule="$r"
        done
        ok "MSS-clamp удалён из зоны $zone"
        input_cmd -- "$fw_exec" --reload
        return 0
    fi
    if [ -n "$mss" ]; then rule="rule tcp-mss-clamp value=$mss"; label="MSS=$mss"; else rule="rule tcp-mss-clamp"; label="MSS=pmtu (авто)"; fi
    fwperm --zone="$zone" --add-rich-rule="$rule" || die "не добавить '$rule' в зону $zone"
    ok "$label в зоне $zone"
    input_cmd -- "$fw_exec" --reload
}

_ipset_family() {
    local f
    f="$($fw_exec --permanent --info-ipset="$1" 2>/dev/null | awk '/family/ {print $NF}' | sed 's/^family=//' | head -n1)"
    echo "${f:-inet}"
}

_ipset_write() {  # <mode> <args...> — применить операцию в выбранных режимах
    local mode="$1"; shift
    case "$mode" in
        rt)   input_cmd -- "$fw_exec" "$@" ;;
        perm) fwperm "$@" ;;
        both) input_cmd -- "$fw_exec" "$@" && fwperm "$@" ;;
        *)    die "_ipset_write: неизвестный режим '$mode'" ;;
    esac
}

_ipset_new() {
    local set="" type="hash:ip" maxelem="" family="inet" a
    for a in "$@"; do
        case "$a" in
            --type=*)    type="${a#*=}" ;;
            --maxelem=*) maxelem="${a#*=}" ;;
            --family=*)  family="${a#*=}" ;;
            --rt|--perm|--both) : ;;
            *) [ -z "$set" ] && set="$a" || die "fwipset new: лишний аргумент '$a'" ;;
        esac
    done
    [ -n "$set" ] || die "fwipset new: укажите имя набора"
    $fw_exec --permanent --info-ipset="$set" >/dev/null 2>&1 && { log "ipset '$set' уже существует"; return 0; }
    local args=(--new-ipset="$set" --type="$type" --option="family=$family")
    [ -n "$maxelem" ] && args+=(--option="maxelem=$maxelem")
    fwperm "${args[@]}" || die "fwipset new: набор '$set' не создан"
}

_ipset_del() {
    local set="$1"
    $fw_exec --permanent --info-ipset="$set" >/dev/null 2>&1 || { log "ipset '$set' уже нет"; return 0; }
    fwperm --delete-ipset="$set" || die "fwipset del: не удалить permanent '$set'"
    $fw_exec --delete-ipset="$set" >/dev/null 2>&1 || true
}

_ipset_sync() {  # <set> <file> — anti-ghost диф-синхронизация: runtime + permanent
    local set="$1" file="$2" fam want cur d a n_add n_del
    [ -r "$file" ] || die "fwipset sync: нет файла '$file'"
    if ! $fw_exec --info-ipset="$set" >/dev/null 2>&1 && ! $fw_exec --permanent --info-ipset="$set" >/dev/null 2>&1; then
        die "fwipset sync: набор '$set' не существует — создайте его (fwipset new $set ...)"
    fi
    fam="$(_ipset_family "$set")"
    want="$(mktemp)"; cur="$(mktemp)"; d="$(mktemp)"; a="$(mktemp)"
    case "$fam" in
        inet6) grep -vE '^[[:space:]]*(#|$)' "$file" 2>/dev/null | grep ':' | grep -E '^[0-9a-fA-F:]+(/[0-9]+)?$' ;;
        *)     grep -vE '^[[:space:]]*(#|$)' "$file" 2>/dev/null | grep -E '^([0-9]{1,3}\.){3}[0-9]{1,3}(/[0-9]+)?$' ;;
    esac | sort -u > "$want"
    n_add=0; n_del=0
    for mode in "" "--permanent"; do
        "$fw_exec" $mode --ipset="$set" --get-entries 2>/dev/null | sort -u > "$cur"
        comm -13 "$want" "$cur" > "$d"
        comm -23 "$want" "$cur" > "$a"
        if [ -s "$d" ]; then run_cmd "$fw_exec" $mode --ipset="$set" --remove-entries-from-file="$d" || true; fi
        if [ -s "$a" ]; then run_cmd "$fw_exec" $mode --ipset="$set" --add-entries-from-file="$a" || true; fi
        if [ -z "$mode" ]; then n_add=$(wc -l < "$a"); n_del=$(wc -l < "$d"); fi
    done
    rm -f "$want" "$cur" "$d" "$a"
    ok "sync '$set' ($fam): записей +${n_add} / -${n_del} (runtime+permanent)"
}

fwipset_cmd() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        cecho sW "fwipset new|del <набор>; fwipset <набор> list|count|check|add|remove|addfile|removefile|sync <арг> [--rt|--perm|--both]"; return 0
    fi
    local cmd1="${1:-}"
    [ -n "$cmd1" ] || die "fwipset: нет аргументов"
    case "$cmd1" in
        new) shift; _ipset_new "$@" ;;
        del) shift; [ -n "${1:-}" ] || die "fwipset del: укажите имя набора"; _ipset_del "$1" ;;
        *)
            local set="$cmd1" verb="${2:-}" entry="" mode="rt"
            [ -n "$verb" ] || die "fwipset '$set': нужна операция: list|count|check|add|remove|addfile|removefile|sync"
            shift 2
            while [ $# -gt 0 ]; do
                case "$1" in
                    --perm) mode="perm" ;;
                    --both) mode="both" ;;
                    --rt)   mode="rt" ;;
                    *)      entry="$1" ;;
                esac
                shift
            done
            local mflag=""
            [ "$mode" = "perm" ] && mflag="--permanent"
            case "$verb" in
                list)       run_cmd "$fw_exec" $mflag --ipset="$set" --get-entries ;;
                count)      local n; n=$("$fw_exec" $mflag --ipset="$set" --get-entries 2>/dev/null | grep -vc '^[[:space:]]*$'); echo "$n" ;;
                check)      [ -n "$entry" ] || die "fwipset check: укажите адрес/подсеть"
                            if "$fw_exec" $mflag --ipset="$set" --query-entry="$entry" >/dev/null 2>&1; then cok "найдено в '$set'"; else cbad "нет в '$set'"; return 1; fi ;;
                add)        [ -n "$entry" ] || die "fwipset add: укажите адрес/подсеть"; _ipset_write "$mode" --ipset="$set" --add-entry="$entry" ;;
                remove)     [ -n "$entry" ] || die "fwipset remove: укажите адрес/подсеть"; _ipset_write "$mode" --ipset="$set" --remove-entry="$entry" ;;
                addfile)    [ -r "$entry" ] || die "fwipset addfile: нет файла '$entry'"; _ipset_write "$mode" --ipset="$set" --add-entries-from-file="$entry" ;;
                removefile) [ -r "$entry" ] || die "fwipset removefile: нет файла '$entry'"; _ipset_write "$mode" --ipset="$set" --remove-entries-from-file="$entry" ;;
                sync)       [ -n "$entry" ] || die "fwipset sync: укажите файл"; _ipset_sync "$set" "$entry" ;;
                *)          die "fwipset: неизвестная операция '$verb'" ;;
            esac
            ;;
    esac
}

_resolv_host() {  # <домен> <v4|v6|both> — stdout: адреса; кэш с TTL
    local d="$1" fam="${2:-both}" ips="" key cf cache_dir="${CACHE_DIR:-/var/cache/fwcmd}" ttl="${RESOLV_TTL:-3600}"
    key="$(printf '%s' "$d" | md5sum | awk '{print $1}')"
    cf="${cache_dir}/dns-${key}-${fam}"
    if [ "$ttl" != "0" ] && [ -r "$cf" ]; then
        local age=$(( $(date +%s) - $(stat -c %Y "$cf" 2>/dev/null || echo 0) ))
        if [ "$age" -lt "$ttl" ]; then cat "$cf"; return 0; fi
    fi
    case "$fam" in
        v4)  ips="$(getent ahostsv4 "$d" 2>/dev/null | awk '{print $1}' | sort -u)" ;;
        v6)  ips="$(getent ahostsv6 "$d" 2>/dev/null | awk '{print $1}' | sort -u)" ;;
        *)   ips="$(getent ahosts   "$d" 2>/dev/null | awk '{print $1}' | sort -u)" ;;
    esac
    if [ -n "$ips" ]; then
        mkdir -p "$cache_dir" 2>/dev/null || true
        [ "$ttl" != "0" ] && printf '%s\n' "$ips" > "$cf"
    fi
    printf '%s\n' "$ips"
}

fwresolv_cmd() {
    if [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ]; then
        cecho sW "fwresolv <домен> [v4|v6|both] — адреса в stdout; fwresolv file <файл> [fam]; fwresolv sync <файл> <ipset> — резолв + диф-заливка в набор (family набора)"; return 0
    fi
    local verb="${1:-}"
    case "$verb" in
        file)
            local file="${2:-}" fam="${3:-both}" d ips total=0 tmp
            [ -r "$file" ] || die "fwresolv file: нет файла '$file'"
            tmp="$(mktemp)"
            while IFS= read -r d; do
                d="${d%%#*}"; d="${d//[[:space:]]/}"
                [ -n "$d" ] || continue
                ips="$(_resolv_host "$d" "$fam")"
                if [ -n "$ips" ]; then printf '%s\n' "$ips" >> "$tmp"; total=$((total+1)); else warn "fwresolv: '$d' не разрешился"; fi
            done < "$file"
            sort -u "$tmp" | grep -vE '^[[:space:]]*$'
            cok "доменов разрешено: ${total}, уникальных адресов: $(grep -c . "$tmp" 2>/dev/null || echo 0)"
            rm -f "$tmp" ;;
        sync)
            local file="${2:-}" set="${3:-}" fam tmp ips
            [ -r "$file" ] || die "fwresolv sync: нет файла '$file'"
            [ -n "$set" ] || die "fwresolv sync: укажите ipset-набор"
            case "$(_ipset_family "$set")" in inet6) fam="v6";; *) fam="v4";; esac
            tmp="$(mktemp)"
            while IFS= read -r d; do
                d="${d%%#*}"; d="${d//[[:space:]]/}"
                [ -n "$d" ] || continue
                ips="$(_resolv_host "$d" "$fam")"
                if [ -n "$ips" ]; then printf '%s\n' "$ips" >> "$tmp"; else warn "fwresolv: '$d' не разрешился"; fi
            done < "$file"
            if [ ! -s "$tmp" ]; then
                err "fwresolv sync: ни один домен не разрешился — набор '$set' не трогаю"
                rm -f "$tmp"; return 1
            fi
            sort -u "$tmp" -o "$tmp"
            _ipset_sync "$set" "$tmp"
            local rc=$?; rm -f "$tmp"; return "$rc" ;;
        "")
            die "fwresolv: нет аргументов" ;;
        *)
            local fam="both"
            case "${2:-}" in v4|v6|both) fam="$2" ;; esac
            local ips; ips="$(_resolv_host "$verb" "$fam")"
            if [ -n "$ips" ]; then echo "$ips"; else warn "fwresolv: '$verb' не разрешился"; return 1; fi ;;
    esac
}

#-> Установочная секция: при установке вырезается из рабочего fwcmd.
#-> INSTALL-ONLY BEGIN

### Генерация файла окружения и подготовка рабочего fwcmd
###########################################################
generate_env() {  # <src> — извлечь ENV-блок установщика в .fwcmd-env
    local src="$1" dir
    dir="$(dirname "$FWCMD_ENV")"
    mkdir -p "$dir" || die "generate_env: не создать каталог $dir"
    sed -n '/^#-> ENV-FILE BEGIN$/,/^#-> ENV-FILE END$/p' "$src" \
        | grep -vE '^#-> ENV-FILE (BEGIN|END)$' > "${FWCMD_ENV}.tmp" || die "generate_env: ENV-блок не найден в ${src}"
    [ -s "${FWCMD_ENV}.tmp" ] || die "generate_env: ENV-блок пуст"
    { printf '#-> .fwcmd-env — общее окружение fwcmd (генерируется установщиком; ручные правки будут перезаписаны)\n\n'; cat "${FWCMD_ENV}.tmp"; } > "$FWCMD_ENV"
    chmod 600 "$FWCMD_ENV"; rm -f "${FWCMD_ENV}.tmp"
    log "окружение обновлено: ${FWCMD_ENV}"
}

fwcmd_strip() {  # <src> — вырезать INSTALL-ONLY и ENV-блок → рабочий fwcmd
    sed '/^#-> INSTALL-ONLY BEGIN$/,/^#-> INSTALL-ONLY END$/d; /^#-> ENV-FILE BEGIN$/,/^#-> ENV-FILE END$/d' "$1"
}

remove_installer() {  # <путь> — самоудаление: AUTO=1 молча, иначе confirm_timeout (WAIT_TIME)
    local f="$1"
    [ -n "$f" ] && [ -f "$f" ] || return 0
    if [ "${AUTO:-0}" = "1" ]; then
        rm -f "$f"; log "Установщик удалён: ${f}"; return 0
    fi
    if confirm_timeout "Удалить установщик '${f}'?" "n"; then
        rm -f "$f"; log "Установщик удалён: ${f}"
    else
        log "Установщик оставлен: ${f}"
    fi
}

maybe_remove_installer() {  # удаляем себя только если файл во временном каталоге (или это curl | bash)
    local self_dir="${SELF%/*}"
    [ -f "$SELF" ] && [ "$self_dir" != "$BIN_DIR" ] || return 0
    case "$self_dir" in
        /tmp|/var/tmp|/dev/shm|"${TMPDIR:-/tmp}") remove_installer "$SELF" ;;
    esac
}

### Установка
##############
fwcmd_install() {
    [ "$1" = "-h" ] || [ "$1" = "--help" ] && { install_usage; exit 0; }
    [[ -n "$1" ]] && AUTO="$1"; [[ -n "$2" ]] && BIN_DIR="$2"
    local src tmp stripped fail=0 link
    if [ -r "$SELF" ] && [ -s "$SELF" ]; then src="$SELF"; else
        src="$(mktemp -t install-fwcmd-XXXXXX)" || die "Не удалось создать временный файл"
        cat > "$src" || die "Не удалось прочитать сам скрипт из stdin (curl | bash)"
        chmod 755 "$src"
        log "Источник установки: stdin -> ${src}"
    fi
    tmp="$(mktemp)" stripped="$(mktemp)" || die "Не удалось создать временный файл"
    trap 'rm -f "${src:-}" "$tmp" "$stripped"' EXIT
    [ -d "$BIN_DIR" ] || mkdir -p "$BIN_DIR" || die "Не могу создать ${BIN_DIR}"
    fwcmd_strip "$src" > "$stripped" || die "Не удалось подготовить рабочий fwcmd"
    [ -s "$stripped" ] || die "fwcmd_strip: рабочий fwcmd получился пустым"
    if [ -f "$BIN_DIR/fwcmd" ]; then
        if cmp -s "$stripped" "$BIN_DIR/fwcmd"; then
            ok "Уже установлена та же версия: ${BIN_DIR}/fwcmd"
            generate_env "$src"          # защита от дрейфа окружения
            maybe_remove_installer
            exit 0
        fi
        confirm "Установлена другая версия — заменить на текущую?" "y" && ok "Замена подтверждена" || { ok "Обновление отменено"; exit 0; }
    else
        confirm "Установить fwcmd в ${BIN_DIR}/fwcmd?" "y" && ok "Установка подтверждена" || { ok "Установка отменена"; exit 0; }
    fi
    install -m 755 "$stripped" "$BIN_DIR/fwcmd" || die "Ошибка установки fwcmd"
    log "установлена в ${BIN_DIR}/fwcmd (ENV- и INSTALL-ONLY секции вырезаны)"
    generate_env "$src"
    log "создаю симлинки..."
    for link in "${SYMLINKS[@]}"; do
        if ln -sfn fwcmd "${BIN_DIR}/${link}" 2>/dev/null; then
            log "${link} -> fwcmd"
        elif [ -e "${BIN_DIR}/${link}" ] && [ ! -L "${BIN_DIR}/${link}" ]; then
            if rm -rf "${BIN_DIR:?}/${link}" 2>/dev/null && ln -sfn fwcmd "${BIN_DIR}/${link}"; then
                log "${link} -> fwcmd (перезаписан)"
            else
                warn "Не смог заменить ${BIN_DIR}/${link} (не файл/каталог? права?)"; fail=$((fail+1))
            fi
        else
            warn "Не смог создать симлинк ${BIN_DIR}/${link} — проверьте права на ${BIN_DIR}"
            fail=$((fail+1))
        fi
    done
    maybe_remove_installer
    if [ "$fail" -eq 0 ]; then ok "Установка завершена."; else err "Установлено частично: ${fail} симлинк(ов) не создан(о) — перечислено выше"; exit 1; fi
}

#-> INSTALL-ONLY END

### Роутер по имени симлинка
#############################
fw_cmd() {
    case "${me_name}" in
        install-fwcmd*) ;;
        *) [ "${1:-}" = "-h" ] || [ "${1:-}" = "--help" ] && { usage; exit 0; } ;;
    esac
    case "${me_name}" in
        install-fwcmd*)  fwcmd_install "$@" ;;
        fwcmd)
            if [ $# -eq 0 ]; then usage; exit 0; fi
            case "$1" in
                -h|--help) usage; exit 0 ;;
                --version|-V) echo "fwcmd ${VERSION}"; exit 0 ;;
            esac
            run_cmd "$fw_exec" "$@" ;;
        fwreload)  fwreload_cmd "$@" ;;
        fwpanic)   fwpanic_cmd "$@" ;;
        fwperm)    fwperm_cmd "$@" ;;
        fwdirect)  fwdirect_cmd "$@" ;;
        fwchk)     input_cmd -- "$chk_cmd" "$chk_args" ;;
        fwctl)     fwctl_cmd "$@" ;;
        fwiface)   fwiface_cmd "$@" ;;
        fwport)    fwport_cmd "$@"; local rc=$?; [ "$rc" -eq 0 ] && cok "найдено (stdout: строки place=...)" || cbad "не найдено"; return "$rc" ;;
        fwservice) fwservice_cmd "$@"; local rc=$?; [ "$rc" -eq 0 ] && cok "найдено (stdout: строки place=...)" || cbad "не найдено"; return "$rc" ;;
        fwzone)    fwzone_cmd "$@" ;;
        fwnet)     fwnet_cmd "$@"; local rc=$?; [ "$rc" -eq 0 ] && cok "источник найден (stdout: строки place=...)" || cbad "источник не найден"; return "$rc" ;;
        fwstate)   fwstate_cmd "$@" ;;
        fwrich)    fwrich_cmd "$@" ;;
        fwmss)     fwmss_cmd "$@" ;;
        fwipset)   fwipset_cmd "$@" ;;
        fwresolv)  fwresolv_cmd "$@" ;;
        *)         run_cmd "$fw_exec" "$@" ;;
    esac
}

fw_cmd "$@"
