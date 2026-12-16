#!/usr/bin/env bash

#### fwcmd — помощник с командами firewalld
###########################################
#-> Пути по умолчанию:
#    ------------------
#    Сам скрипт..."/usr/local/bin/fwcmd"
#    Симлинки....."/usr/local/bin/fwreload"
#                 "/usr/local/bin/fwperm"
#                 "/usr/local/bin/fwctl"
#
#-> Установка:
#    ----------
# $(mktemp -d -t install-fwcmd-XXXXXX)
#    Сохранить/переименовать в "install-fwcmd.sh" и запустить.
#    (После подтверждения, будет установлен со всеми симлинками в /usr/local/bin, а сам установщик будет удалён.)
#-> или:
#    "install-fwcmd.sh 1, если в неинтерактивном режиме, с автоподтверждением (1 — да, 0 — нет).
#    "install-fwcmd.sh [0|1] ~/bin", если в PATH.
#
#-> Проверка:
#    ---------
#    "fwcmd --version"....Должен вернуть номер версии
#    "fwcmdreload"........Должен ответить "success"
#
#######################################################
#-> Использование:
#    --------------
#    Сам скрипт один, при установке создаёт симлинки на самого себя.
#    Имя файла (симлинка), является первым аргументом (командой/функцией) при запуске скрипта.
#    Отсюда:
#    `fwcmd`.............................`firewall-cmd`  - Примет любое количество, любых аргументов.
#                                                          Ответ будет получен от самомго firewall-cmd.
#    `fwreload`.................`firewall-cmd --reload`  - Перечитает правила. Аргументы не требуются.
#    `fwperm`................`firewall-cmd --permanent`  - Добавит/удалит соответствующее правило постоянно.
#                                                          Примет любое количество, любых аргументов.
#                                                          Ответ будет получен от самомго firewall-cmd.
#    `fwdirect`.......................`fwperm --direct`  - Добавит/удалит direct правило постоянно.
#                                                          Примет любое количество, любых аргументов.
#                                                          Ответ будет получен от самомго firewall-cmd.
#    `fwchk`.......`firewall-offline-cmd --check-config` - Проверит конфигурацию без применения.
#                                                          Аргументы не требуются.
#    `fwctl`..............`systemctl [команды] [служба]` - Управление служюой firewalld.
#    `[команда] [-h|--help]`...............................Покажет справку по fwcmd.
#
#
#    Управление службой:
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
#-> Перекати-поле: объекты firewalld по имени симлинка.
#    Грамматика: new|del|mod-<имя>[-TARGET], TARGET: ACCEPT|REJECT|DROP.
#    Тип объекта задаёт каталог симлинка: zones/ или policies/.
#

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
PROGRAM="${me_name%*}"
ARGS=( "$@" )

#-> Static vars:
# Выводить отладочные сообщения
dbg=1
VERSION="v0.1.0"
AUTO=0
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|Error|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

BIN_DIR="/usr/local/bin"
SYMLINKS=( "fwreload" "fwperm" "fwdirect" "fwchk" "fwctl" )

fw_exec="firewall-cmd"
chk_cmd=firewall-offline-cmd
chk_args="--check-config"

fw_service="firewalld.service"
fwctl_exec="systemctl"

#-> Telegram bot vars:
TG_NOTIFY=1
TG_CONFIG="/etc/awg-bot.conf"
# Выводить отладочные сообщения
dbg=1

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
prompt_yn() { local s="[y/N/q]"; [ "${2,,}" = "y" ] && s="[Y/n/q]"; cprintf sW "$1 $s: "; }

#-> Агенту: tg_notify — одиночный sendMessage в чат ADMIN_ID из awg-bot.conf.
#   Молчит при отсутствии конфига/переменных? НЕТ: die — промолчать нельзя, нечитаемая конфа проявится на первом же уведомлении молчанием.
tg_notify()   { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_notify: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="$*" >/dev/null; }
tg_ask()      { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_ask: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="${1:-Требуется подтверждение}" >/dev/null; die "tg_ask: ожидание ответа через getUpdates — не реализовано (заглушка)"; }

ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }
overlay_cmd() { local fork="$1"; shift; [ "$1" = "--" ] && shift; local out rc v msg; out="$("$@")"; rc=$?; RC=$rc; OUT="$out"; if [ "$fork" = "--" ]; then if [ "$rc" -eq 0 ] && [[ "$out" =~ (${DEF_OK_RE}) ]]; then v=0; msg="$out"; elif [ "$rc" -eq 0 ] && [ -z "$out" ]; then v=0; msg="успех без вывода"; elif [[ "$out" =~ (${DEF_FAIL_RE}) ]] || [ "$rc" -ne 0 ]; then v=1; msg="$out"; else [ "$dbg" -eq 1 ] && answer_box "Неожиданный вывод: ${out:-пусто}"; [ "${TG_NOTIFY:-0}" = 1 ] && tg_notify "${me_name}: неожиданный вывод: ${out:-пусто}"; v=1; msg=""; fi; [ "$v" -eq 0 ]; ok "$msg"; return "$v"; fi; [[ "$(declare -p "$fork" 2>/dev/null)" == "declare -A"* ]] || die "overlay_cmd: '$fork' — не ассоциативный массив"; local tk="${fork}[true]" fk="${fork}[false]" ak="${fork}[answer]"; local ok_re="${!tk}" fail_re="${!fk}" ans_re="${!ak}"; if [ "$rc" -eq 0 ] && [ -n "$ok_re" ] && [[ "$out" =~ ($ok_re) ]]; then v=0; elif [ -n "$fail_re" ] && [[ "$out" =~ ($fail_re) ]]; then v=1; elif [ "$rc" -ne 0 ]; then v=1; else v=2; fi; return "$v"; }
input_cmd()   { [ "$dbg" -eq 1 ] && cmd "${@:3}"; overlay_cmd "$@"; }
run_cmd()     { [ "$dbg" -eq 1 ] && cmd "$@"; "$@"; }

#-> Агенту: confirm — контракт: 0 = да, 1 = нет, "q"/"quit" = чистый выход из скрипта (exit 0; trap подберёт SYSCTL_TMP).
#   НЕ exit ни при каком отказе. AUTO=1 проходит насквозь. Пустой Enter = дефолт; нет tty = die.
confirm() { [ "${AUTO:-0}" = "1" ] && { log "AUTO"; return 0; }; [ -t 0 ] || die "Нет tty — используй -y"; while read -r -p "$(prompt_yn "$1" "${2:-n}")" a < /dev/tty; do case "${a,,}" in q|quit) warn "Выход"; cprintf sW " 🔚 Очередь не применена.\n" >&2; exit 0 ;; y|yes) return 0 ;; n|no) warn "Пропущено"; return 1 ;; "") [ "${2:-n}" = "y" ] && return 0 || { warn "Пропущено"; return 1; } ;; *) continue ;; esac; done; }



ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }
overlay_cmd() { local fork="$1"; shift; [ "$1" = "--" ] && shift; local out rc v msg; out="$("$@")"; rc=$?; RC=$rc; OUT="$out"; if [ "$fork" = "--" ]; then if [ "$rc" -eq 0 ] && [[ "$out" =~ (${DEF_OK_RE}) ]]; then v=0; msg="$out"; elif [ "$rc" -eq 0 ] && [ -z "$out" ]; then v=0; msg="пусто (уже выполнено)"; elif [[ "$out" =~ (${DEF_FAIL_RE}) ]] || [ "$rc" -ne 0 ]; then v=1; msg="$out"; else [ "$dbg" -eq 1 ] && answer_box "Неожиданный вывод: ${out:-пусто}"; [ "${TG_NOTIFY:-0}" = 1 ] && tg_notify "${me_name}: неожиданный вывод: ${out:-пусто}"; v=1; msg=""; fi; [ "$v" -eq 0 ]; ok "$msg"; return "$v"; fi; [[ "$(declare -p "$fork" 2>/dev/null)" == "declare -A"* ]] || die "overlay_cmd: '$fork' — не ассоциативный массив"; local tk="${fork}[true]" fk="${fork}[false]" ak="${fork}[answer]"; local ok_re="${!tk}" fail_re="${!fk}" ans_re="${!ak}"; if [ "$rc" -eq 0 ] && [ -n "$ok_re" ] && [[ "$out" =~ ($ok_re) ]]; then v=0; elif [ -n "$fail_re" ] && [[ "$out" =~ ($fail_re) ]]; then v=1; elif [ "$rc" -ne 0 ]; then v=1; else v=2; fi; return "$v"; }
input_cmd()   { [ "$dbg" -eq 1 ] && cmd "${@:3}"; overlay_cmd "$@"; }
run_cmd()     { [ "$dbg" -eq 1 ] && cmd "$@"; "$@"; }
tg_notify()   { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_notify: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="$*" >/dev/null; }

confirm() { local a; [ "${AUTO:-0}" = "1" ] && { log "Автоподтверждение: -y"; return 0; }; [ -t 0 ] || [ -t 1 ] || die "Нет интерактивного терминала — используйте -y"; read -r -p "$(prompt_yn "${1:-Уверены?}" "${2:-n}")" a < /dev/tty || die "Поток ввода закрыт — используйте -y"; a="${a:-${2:-n}}"; case "${a,,}" in y|yes) return 0;; *) warn "Отменено пользователем"; exit 0;; esac; }

fwcmd_install() {
    [ "$1" = "-h" ] || [ "$1" = "--help" ] && { install_usage; exit 0; }
    [[ -n "$1" ]] && AUTO="$1"; [[ -n "$2" ]] && BIN_DIR="$2"
    local src
    if [ -r "$SELF" ] && [ -s "$SELF" ]; then src="$SELF"; else
        src="$(mktemp -t install-fwcmd-XXXXXX)" || die "Не удалось создать временный файл"
        cat > "$src" || die "Не удалось прочитать сам скрипт из stdin (curl | bash)"
        chmod 755 "$src"; trap 'rm -f "$src"' EXIT
        log "Источник установки: stdin -> ${src}"
    fi
    [ -d "$BIN_DIR" ] || mkdir -p "$BIN_DIR" || die "Не могу создать ${BIN_DIR}"
    if [ -f "$BIN_DIR/$PROGRAM" ]; then
        cmp -s "$src" "$BIN_DIR/$PROGRAM" && { ok "Уже установлена та же версия: ${BIN_DIR}/${PROGRAM}"; exit 0; }
        confirm "Установлена другая версия — заменить на текущую?" "y" && ok "Замена подтверждена" || { ok "Обновление отменено"; exit 0; }
    else
        confirm "Установить ${PROGRAM} в ${BIN_DIR}?" "y" && ok "Установка подтверждена" || { ok "Установка отменена"; exit 0; }
    fi
    install -m 755 "$src" "$BIN_DIR/$PROGRAM" || die "Ошибка установки ${PROGRAM}"
    log "установлена в ${BIN_DIR}/${PROGRAM}"
    log "создаю симлинки..."
    local fail=0
    for link in "${SYMLINKS[@]}"; do
        if ln -sfn "$PROGRAM" "${BIN_DIR}/${link}" 2>/dev/null; then
            log "- ${link} -> ${PROGRAM}"
        elif [ -e "${BIN_DIR}/${link}" ] && [ ! -L "${BIN_DIR}/${link}" ]; then
            if rm -rf "${BIN_DIR:?}/${link}" 2>/dev/null; then
                if ln -sfn "$PROGRAM" "${BIN_DIR}/${link}"; then
                    log "- ${link} -> ${PROGRAM} (перезаписан)"
                else
                    warn "Не смог создать симлинк ${BIN_DIR}/${link} после удаления"; fail=$((fail+1))
                fi
            else
                warn "Не смог удалить ${BIN_DIR}/${link} (не файл/каталог? права?)"; fail=$((fail+1))
            fi
        else
            warn "Не смог создать симлинк ${BIN_DIR}/${link} — проверьте права на ${BIN_DIR}"
            fail=$((fail+1))
        fi
    done
    # чистим только временное: mktemp-копию убирает trap, а SELF удаляем, только если сам лежит во временном каталоге (скачали в /tmp и запустили)
    local self_dir="${SELF%/*}"
    if [ -f "$SELF" ] && [ "$self_dir" != "$BIN_DIR" ]; then
        case "$self_dir" in
            /tmp|/var/tmp|/dev/shm|"${TMPDIR:-/tmp}")
                rm -f "$SELF"; log "Установщик удалён: ${SELF}" ;;
        esac
    fi
    trap - EXIT
    if [ "$fail" -eq 0 ]; then ok "Установка завершена."; else err "Установлено частично: ${fail} симлинк(ов) не создан(о) — перечислено выше"; exit 1; fi
}

usage() { sed -n '25,46p' "${SELF}" | sed 's/^# \{0,1\}//'; }
install_usage() { sed -n '2,25p' "${SELF}" | sed 's/^# \{0,1\}//'; }
ctl_usage() { sed -n '42,60p' "${SELF}" | sed 's/^# \{0,1\}//'; }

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
        -rl|reload)       input_cmd "$fw_exec" --reload ;;
        -st|status)       run_cmd $fwctl_exec status $fw_service ;;   # сырой вывод, краски systemctl сохранены
        -cc|chk_conf)     input_cmd "$chk_cmd" "$chk_args" ;;
        -j |journ)        run_cmd journalctl -xeu $fw_service ;;
        -h |--help)       ctl_usage ;;
          *) { err "Неизвестный аргумент '$1'"; ctl_usage; exit 2; } ;;
    esac
}

pw_parse() {
    local me="${me_name%.sh}"
    case "$me" in
        new-*|del-*|mod-*) ;;
        *) die "pw: '$me_name' не подходит под грамматику new|del|mod-<имя>[-TARGET]" ;;
    esac
    PW_VERB="${me%%-*}"; me="${me#*-}"; PW_TARGET=""
    case "${me##*-}" in
        ACCEPT|REJECT|DROP) PW_TARGET="${me##*-}"; me="${me%-*}" ;;
    esac
    PW_NAME="$me"
    [ -n "$PW_NAME" ] || die "pw: пустое имя объекта"
}
# каталог симлинка решает, ЧТО это (не разрешая сам симлинк!)
pw_kind() {
    local here; here="$(dirname "$0")"; here="$(cd "$here" 2>/dev/null && pwd)" || return 1
    case "${here##*/}" in
        zones)    PW_KIND="zones" ;;
        policies) PW_KIND="policies" ;;
        *)        return 1 ;;
    esac
}

pwperm() {
    declare -A RESP=([true]="success" [false]="error|fail" [answer]="")
    input_cmd RESP -- "$fw_exec" --permanent "$@" && return 0
    local rc=$?; [ "$rc" -eq 2 ] && warn "Ответ firewalld: $OUT"
    return "$rc"
}

# pw_exists zone|policy <имя>
pw_exists() {
    "$fw_exec" --permanent "--get-$1s" 2>/dev/null | grep -qw "$2"
}

pw_cmd() {
    pw_parse
    pw_kind || die "pw: запускайте симлинк из каталога zones/ или policies/ (сейчас: '$(dirname "$0")')"
    local d="--zone=$PW_NAME"; [ "$PW_KIND" = policies ] && d="--policy=$PW_NAME"
    case "$PW_VERB" in
        new)
            if pw_exists "${PW_KIND%s}" "$PW_NAME"; then
                ok "${PW_KIND%s} $PW_NAME уже существует"
            else
                pwperm "--new-$PW_KIND=$PW_NAME" || die "не создать $PW_KIND $PW_NAME"
            fi
            [ -n "$PW_TARGET" ] && pwperm "$d" --set-target="$PW_TARGET"
            case "$PW_TARGET" in
                ACCEPT) pwperm "$d" --set-description="All network connections are accepted." ;;
                *)      pwperm "$d" --set-description="$PW_NAME" ;;
            esac
            pwperm "$d" --set-short="$PW_NAME" ;;
        del)
            pw_exists "${PW_KIND%s}" "$PW_NAME" || { ok "${PW_KIND%s} $PW_NAME уже нет"; return 0; }
            confirm "Удалить $PW_KIND '$PW_NAME'?" "y" || return 0
            pwperm "--delete-$PW_KIND=$PW_NAME" ;;
        mod)
            [ $# -gt 0 ] || die "mod требует аргументов firewalld: mod-$PW_NAME --add-port=8080/tcp"
            pwperm "$d" "$@" ;;
    esac
    input_cmd -- "$fw_exec" --reload
}

fw_cmd() {
    [ "${me_name}" != "install-fwcmd.sh" ] && ([ "$1" = "-h" ] || [ "$1" = "--help" ]) && { usage; exit 0; }
    case "${me_name}" in
        fwreload)           input_cmd -- "$fw_exec" --reload ;;
        fwrun2perm)         input_cmd -- "$fw_exec" --runtime-to-permanent ;;
        fwperm) [ $# -eq 0 ] && { err "fwperm требует аргументов"; usage; exit 2; }; declare -A RESP=([true]="success" [false]="error|fail" [answer]=""); input_cmd RESP -- "$fw_exec" --permanent "$@" && ok "success" || { [ "$?" -eq 2 ] && answer_box "Ответ команды: $OUT" || ok "отказ"; }; unset RESP ;;
        fwdirect) [ $# -eq 0 ] && { err "fwdirect требует аргументов"; usage; exit 2; }; declare -A RESP=([true]="success" [false]="error|fail" [answer]=""); input_cmd RESP -- fwperm --direct "$@" && ok "success" || { [ "$?" -eq 2 ] && answer_box "Ответ команды: $OUT" || ok "отказ"; }; unset RESP ;;
        fwchk)              input_cmd -- "$chk_cmd" "$chk_args" ;;
        fwctl)              fwctl_cmd "$@" ;;
        install-fwcmd.sh)   fwcmd_install "$@" ;;
        new-*|del-*|mod-*)  pw_cmd "$@" ;;
        *)                  run_cmd "$fw_exec" "$@" ;;
    esac
}

fw_cmd "$@"

#-> Агенту
# Строго: прочитать всё до конца и сначала хорошенько подумать, не торопиться!
# Ниже старые функции, твои же наброски, они часто повторяют действия друг друга.
# Нужно посмотреть на всё разом и как бы со стороны, чтобы потом не переделывать сто раз,
# а просто чуть корректировать и/или дополнять. Идея всё таже, имя фпайла/симлинка,
# имя папки, имя хоста, подсеть, условия запуска, зона, время суток, переменные окружения,
# откуда и с какими аргументами его скачали и куда положили при этом, любое обстоятельство,
# которое доступно скрипту, может быть использовано в его работе.
#
# Ниже функции, которых не хватает, но они из другого скрипта, тут философия дугая.
# Обязательно учитываем возможность того, что некоторые функции используются для проверок
# и должны вернуть сухой результат в виде имени зоны, имени интерфейса и т.п.
#
# Следующую функцию, надо адаптировать под использование ключа -f|full с "fwreload",
# добавить в справку и проверить.
#
# Полный reload (сбрасывает также ICMP-настройки)
#fwreload() { fw --complete-reload; }

#-> Агенту
# Следующую функцию, возможно использовать как свитчер без аргументов если,
# то каждый запуск переключает режим с отображением в терминале
# и 0|1 или true|false, при вызове без терминала.
#
### Panic mode
########################################
fwpanic() {
  local action="$1"
  case "$action" in
    --on)  fw --panic-on  ;;
    --off) fw --panic-off ;;
    --query) fw --query-panic ;;
    *) echo "Использование: fwpanic <--on|--off|--query>"; return 1 ;;
  esac
}

### Проверки
########################################
#-> Агенту:
# думаю сделать что-то типа поиска, где первый агрумент номер порта, а дальше любые аргументы:
# зоны, сервисы, tcp/udp... Ну что ещё может понадобиться?
# Функция старая, она как намёк просто и ниже все такие.
#
# (старое описание) Проверить порт везде: прямые порты + порты внутри сервисов, runtime + permanent
#fwport() {
#  local port="$1" found=1
#  for mode in "" "$perm"; do
#    for zone in $($FW_RUN $mode --get-zones 2>/dev/null); do
#      # Прямой порт в зоне
#      if $FW_RUN $mode --zone="$zone" --list-ports 2>/dev/null | grep -qw "$port"; then
#        found=0; break 2
#      fi
#      # Порт внутри сервиса
#      for svc in $($FW_RUN $mode --zone="$zone" --list-services 2>/dev/null); do
#        if $FW_RUN $mode --service="$svc" --get-ports 2>/dev/null | grep -qw "$port"; then
#          found=0; break 3
#        fi
#      done
#    done
#  done
#  return "$found"
#}
#
#-> Агенту:
# Тоже самое. Не забываем добавлять в справку и в симлинки, если есть что-то похожее,
# типа fwreload, добавляем аргументы.
#
# Проверить сервис везде (runtime + permanent)
#fwservice() {
#  local svc="$1" found=1
#  for mode in "" "$perm"; do
#    for zone in $($FW_RUN $mode --get-zones 2>/dev/null); do
#      $FW_RUN $mode --zone="$zone" --list-services | grep -oq "$svc" 2>/dev/null && found=0; break 2 || found=1; break
#    done
#  done
#  return "$found"
#}
#
#-> Агенту:
# Ниже мне очень нужная функция. Тут надо проверять всё в зоне, пример:
# сначала надо найти где интерфейс, потом проврить включён ли в зоне NAT,
# есть ли в зоне нужный порт или сервис, какие правила юзает, какими полиси пользуется.
#
# Проверить интерфейс в зоне (runtime + permanent)
#fwchkzone() {
#  local iface="$1" found=1
#  for mode in "" "$perm"; do
#    for zone in $($FW_RUN $mode --get-zones 2>/dev/null); do
#      if $FW_RUN $mode --zone="$zone" --list-interfaces 2>/dev/null | grep -qw "$iface"; then
#        found=0; break 2
#      fi
#    done
#  done
#  return "$found"
#}
#
#-> Агенту:
# Ниже функция, которую возможно использовать в предыдущей, а эту удалить.
#
# Проверить source IP/подсеть в зонах (runtime + permanent)
#fwchk_net() {
#  local src="$1" found=1
#  for mode in "" "$perm"; do
#    for zone in $($FW_RUN $mode --get-zones 2>/dev/null); do
#      if $FW_RUN $mode --zone="$zone" --list-sources 2>/dev/null | grep -qw "$src"; then
#        found=0; break 2
#      fi
#    done
#  done
#  return "$found"
#}
#
#-> Агенту
# Вот следущая функция возможно должна быть большой, она мои глаза,
# должна показывать всё по запросам. Не привязывайся именно к зонам, и "state",
# Возможно она объединит несколько функции и это было бы очень неплохо.
# Впрочем, начнём с малого, потом по ходу разберёмся.
#
### Логи и состояние
########################################
#fwstate() {
#  local action="${1:---state}"
#  case "$action" in
#    --state)      fw --state ;;
#    --list-all)   fw --zone="${2:-public}" --list-all ;;
#    --list-all-zones) fw --list-all-zones ;;
#    --get-default) fw --get-default-zone ;;
#    *)
#      echo "Использование: fwstate <--state|--list-all [zone]|--list-all-zones|--get-default>"
#      return 1
#      ;;
#  esac
#}
#
#-> fwdirect — универсальный direct rule
#fwdirect() {
#  local action="$1" family="$2" table="$3" chain="$4" prio="$5"
#  shift 5
#  case "$action" in
#    --add)
#      $fw $perm --direct --add-rule "$family" "$table" "$chain" "$prio" "$@" ;;
#    --remove)
#      $fw $perm --direct --remove-rule "$family" "$table" "$chain" "$prio" "$@" 2>/dev/null || true ;;
#    *)
#      echo "Использование: fwdirect <--add|--remove> <ipv4|ipv6> <table> <chain> <prio> <rule...>"
#      return 1 ;;
#  esac
#}
#
#-> Агенту
# Лишнее, что касается проверок, можно либо не включать в функции, либо использовать самими проверками 
# Вот я и думаю, как лучше, по моему, всегда лучше использовать однострочный конвейер, 
# если это возмоно...
#
### Rich rules:
###############
# Действия: --add, --remove, --list, --check
#fwrich() {
#  local action="$1" zone="$2" rule="$3" dbg="${DBG:-0}"
#  case "$action" in
#    --add)
#      fw $perm --zone="$zone" --add-rich-rule="$rule" ;;
#    --remove)
#      fw $perm --zone="$zone" --remove-rich-rule="$rule" ;;
#    --list)
#      fw --zone="${zone:-public}" --list-rich-rules ;;
#    --check)
#      fw $perm --zone="$zone" --query-rich-rule="$rule" ;;
#    *)
#      echo "Использование: fwrich <--add|--remove|--list|--check> [zone] [rule]"
#      return 1
#      ;;
#  esac
#}
#
#-> Агенту
# К этой функции нужна функция работы с rich-rule, ну и вообще подумать,
# что нужно и как это лучше сделать, по идее, мне нужно чтобы какой-то
# демон или скрипт из планировщика, или по событию динамически менялись значения.
# Пока сам не понимаю до конца, как лучше сделать. 
# По идее у firewalld и у ядра есть и свои инструменты для динамического тюнинга.
# А! Удалять тоже нужно, тут этого не было.
#
### fwmss:
##########
# Использование:
# fwmss                          # pmtu (авто), зона по умолчанию
# fwmss internal                 # pmtu (авто), зона internal
# fwmss public 1380              # фиксированный MSS=1380, зона public
# fwmss awg-clients-port 1360    # для порта
#fwmss() {
#  local zone="${1:-public}"
#  local mss="$2"   # пусто = pmtu (авто), число = фиксированный MSS
#  local rule='rule tcp-mss-clamp'
#  [[ -n "$mss" ]] && rule="rule tcp-mss-clamp value=$mss"
#  fw $perm --zone="$zone" --add-rich-rule="$rule"
#  fwreload
#  if [[ -n "$mss" ]]; then
#    success_box "MSS=$mss в зоне $zone"
#  else
#    success_box "MSS=pmtu (авто) в зоне $zone"
#  fi
#}
