#!/usr/bin/env bash

set -o pipefail

### Colors:
###########
_c() { [ $# == 0 ] && printf "\e[0m" || printf "$1" | sed 's/\(.\)/\1;/g;s/\([SDIUFNHT]\)/2\1/g;s/\([KRGYBMCW]\)/3\1/g;s/\([krgybmcw]\)/4\1/g;y/SDIUFNHTsdiufnhtKRGYBMCWkrgybmcw/12345789123457890123456701234567/;s/^\(.*\);$/\\e[\1m/g'; }
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cecho() { printf "$(_c "$1")%b\033[0m\n" "$2"; }; ok_color() { cecho Gs "$*"; }; err_color() { cecho Rs "$*"; }; else cecho() { printf '%b\n' "$2"; }; ok_color() { echo "$*"; }; err_color() { echo "$*"; }; fi
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then cprintf() { printf "$(_c "$1")%b\033[0m" "$2"; }; else cprintf() { printf '%b' "$2"; }; fi

RED=$(_c R); ORANGE=$(_c Y); GREEN=$(_c G); NC=$(_c);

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
VERSION="v0.0.1"
AUTO=0
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|Error|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

SYSCONF_DIR="/etc"
VPN_DIR="${SYSCONF_DIR}/VPN"
VPN_CONFIGS="${VPN_DIR}/configs"
VPN_HELPERS="${VPN_DIR}/helpers"
VPN_SCRIPTS="${VPN_HELPERS}/scripts"

AMNEZIAWG_DIR="${SYSCONF_DIR}/amnezia/amneziawg"

# Устанавливается в функции и по запросу, определяет AWG_IF с которым работаем дальше
# При AUTO=1, берётся значение fallback из AWG_IF. 
AWG_IFACE=""
AWG_IF="${AWG_IFACE:-awg31}"
# Устанавливается в функции и по запросу
EXT_IF=""
AWG_SERVICE="awg-quick@${AWG_IF}"
CLIENTS_HOME="${VPN_CONFIGS}/${AWG_IF}/clients"
SCRIPTS_DIR="${VPN_CONFIGS}/${AWG_IF}/scripts"

dnf_kmod_pkgs="kmod-amneziawg amneziawg-tools qrencode"
dnf_dkms_pkgs="amneziawg-dkms amneziawg-tools qrencode"

# Версия протокола AmneziaWG, записанная в сгенерированные конфигурации.
#   3 = AmneziaWG 3.1 (по умолчанию для семейства RHEL)
#   2 = AmneziaWG 2.0 (устаревшая версия; всегда используется в Debian/Ubuntu)
# Принудительно используйте устаревший формат с помощью флага --awg2.
AWG2=0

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

tg_notify() { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_notify: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="$*" >/dev/null; }
tg_ask()    { [ -n "${BOT_TOKEN:-}" ] && [ -n "${ADMIN_ID:-}" ] || die "tg_ask: не заданы BOT_TOKEN/ADMIN_ID"; curl -s "https://api.telegram.org/bot${BOT_TOKEN}/sendMessage" -d chat_id="${ADMIN_ID}" -d text="${1:-Требуется подтверждение}" >/dev/null; die "tg_ask: ожидание ответа через getUpdates — не реализовано (заглушка)"; }

ask() { local a d="${2:-Y}"; if [ -t 0 ]; then read -r -p "$(prompt_yn "${1:-Продолжить?}" "$d")" a < /dev/tty; a="${a:-$d}"; case "${a,,}" in y|yes) return 0;; *) return 1;; esac; else tg_ask "$1"; fi; }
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

for _cli_arg in "$@"; do
	case "${_cli_arg}" in
	--awg2) 	AWG2=1 ;;
	esac
done

function isRoot() {
	if [ "${EUID}" -ne 0 ]; then
		die "Запускать от root"
	fi
}

function checkVirt() {
	[ "$(systemd-detect-virt)" != "openvz" ] 2>/dev/null || die "OpenVZ не поддерживается"
	if [ "$(systemd-detect-virt)" == "lxc" ]; then
		err "LXC не поддерживается (пока)."
		err "Технически WireGuard может работать в контейнере LXC,"
		err "но модуль ядра должен быть установлен на хосте,"
		err "контейнер должен быть запущен с определенными параметрами"
		die "и в контейнере должны быть установлены только инструменты."
	fi
}

function checkOS() {
	source /etc/os-release
	OS="${ID}"
	if [[ ${OS} == "debian" || ${OS} == "raspbian" ]]; then
		if [[ ${VERSION_ID} -lt 11 ]]; then
			die "Ваша версия Debian (${VERSION_ID}) не поддерживается. Пожалуйста, используйте Debian 11 Bullseye или более позднюю версию"
		fi
		OS=debian
	elif [[ ${OS} == "ubuntu" ]]; then
		RELEASE_YEAR=$(echo "${VERSION_ID}" | cut -d'.' -f1)
		if [[ ${RELEASE_YEAR} -lt 20 ]]; then
			die "Ваша версия Ubuntu (${VERSION_ID}) не поддерживается. Пожалуйста, используйте Ubuntu 20.04 или более позднюю версию"
		fi
	elif [[ ${OS} == "fedora" ]]; then
		if [[ ${VERSION_ID} -lt 39 ]]; then
			die "Ваша версия Fedora (${VERSION_ID}) не поддерживается. Пожалуйста, используйте Fedora 39 или более позднюю версию"
		fi
	elif [[ ${OS} == 'centos' ]] || [[ ${OS} == 'rhel' ]] || [[ ${OS} == 'almalinux' ]] || [[ ${OS} == 'rocky' ]]; then
		if [[ ${VERSION_ID} == 7* ]] || [[ ${VERSION_ID} == 8* ]]; then
			die "Ваша версия CentOS (${VERSION_ID}) не поддерживается. Пожалуйста, используйте CentOS 9 или более позднюю версию"
		fi
	else
		die "Похоже, вы запускаете этот установщик не в системе Debian, Ubuntu, Fedora, CentOS, AlmaLinux или Rocky Linux"
	fi
}

#-> Агенту:
# Здесь нужно ДОБАВИТЬ, что если определена и не пустая переменная
# CLIENTS_HOME, убедительно сделать mkdir -p "${CLIENTS_HOME}", права на папку 0700
# и выдать HOME_DIR="${CLIENTS_HOME}". 
# Далее по скрипту учитываем этот момент.
#
function getHomeDirForClient() {
	local CLIENT_NAME=$1
	if [ -z "${CLIENT_NAME}" ]; then
		die "getHomeDirForClient() требует имя клиента в качестве аргумента"
	fi
	# Домашний каталог пользователя, в который будет записана конфигурация клиента
	if [ -e "/home/${CLIENT_NAME}" ]; then
		# Если $1 это user name
		HOME_DIR="/home/${CLIENT_NAME}"
	elif [ "${SUDO_USER}" ]; then
		# Если нет, использую SUDO_USER
		if [ "${SUDO_USER}" == "root" ]; then
			# Если запущено sudo как root
			HOME_DIR="/root"
		else
			HOME_DIR="/home/${SUDO_USER}"
		fi
	else
		# Если не SUDO_USER, использую /root
		HOME_DIR="/root"
	fi
	echo "$HOME_DIR"
}

function initialCheck() { isRoot; checkVirt; checkOS; }

#-> Агенту:
# Ниже конструкции с until и read возможно заменить нашими функциями ask?
#
function readJminAndJmax() {
	SERVER_AWG_JMIN=0
	SERVER_AWG_JMAX=0
	until [[ ${SERVER_AWG_JMIN} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_JMIN} >= 1 )) && (( ${SERVER_AWG_JMIN} <= 1280 )); do
		read -rp "Серверный AmneziaWG Jmin [1-1280]: " -e -i 50 SERVER_AWG_JMIN
	done
	until [[ ${SERVER_AWG_JMAX} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_JMAX} >= 1 )) && (( ${SERVER_AWG_JMAX} <= 1280 )); do
		read -rp "Серверный AmneziaWG Jmax [1-1280]: " -e -i 1000 SERVER_AWG_JMAX
	done
}

function generateS1AndS2() {
	RANDOM_AWG_S1=$(shuf -i15-150 -n1)
	RANDOM_AWG_S2=$(shuf -i15-150 -n1)
}

function readS1AndS2() {
	SERVER_AWG_S1=0
	SERVER_AWG_S2=0
	until [[ ${SERVER_AWG_S1} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_S1} >= 15 )) && (( ${SERVER_AWG_S1} <= 150 )); do
		read -rp "Серверный AmneziaWG S1 [15-150]: " -e -i ${RANDOM_AWG_S1} SERVER_AWG_S1
	done
	until [[ ${SERVER_AWG_S2} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_S2} >= 15 )) && (( ${SERVER_AWG_S2} <= 150 )); do
		read -rp "Серверный AmneziaWG S2 [15-150]: " -e -i ${RANDOM_AWG_S2} SERVER_AWG_S2
	done
}

function generateH1AndH2AndH3AndH4() {
	RANDOM_AWG_H1=$(shuf -i5-2147483647 -n1)
	RANDOM_AWG_H2=$(shuf -i5-2147483647 -n1)
	RANDOM_AWG_H3=$(shuf -i5-2147483647 -n1)
	RANDOM_AWG_H4=$(shuf -i5-2147483647 -n1)
}

function readH1AndH2AndH3AndH4() {
	SERVER_AWG_H1=0
	SERVER_AWG_H2=0
	SERVER_AWG_H3=0
	SERVER_AWG_H4=0
	until [[ ${SERVER_AWG_H1} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_H1} >= 5 )) && (( ${SERVER_AWG_H1} <= 2147483647 )); do
		read -rp "Серверный AmneziaWG H1 [5-2147483647]: " -e -i ${RANDOM_AWG_H1} SERVER_AWG_H1
	done
	until [[ ${SERVER_AWG_H2} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_H2} >= 5 )) && (( ${SERVER_AWG_H2} <= 2147483647 )); do
		read -rp "Серверный AmneziaWG H2 [5-2147483647]: " -e -i ${RANDOM_AWG_H2} SERVER_AWG_H2
	done
	until [[ ${SERVER_AWG_H3} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_H3} >= 5 )) && (( ${SERVER_AWG_H3} <= 2147483647 )); do
		read -rp "Серверный AmneziaWG H3 [5-2147483647]: " -e -i ${RANDOM_AWG_H3} SERVER_AWG_H3
	done
	until [[ ${SERVER_AWG_H4} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_H4} >= 5 )) && (( ${SERVER_AWG_H4} <= 2147483647 )); do
		read -rp "Серверный AmneziaWG H4 [5-2147483647]: " -e -i ${RANDOM_AWG_H4} SERVER_AWG_H4
	done
}

# --- AmneziaWG 3.1 helpers -------------------------------------------------

function generateS3AndS4() {
	RANDOM_AWG_S3=$(shuf -i15-150 -n1)
	RANDOM_AWG_S4=$(shuf -i15-150 -n1)
}

function readS3AndS4() {
	SERVER_AWG_S3=0
	SERVER_AWG_S4=0
	until [[ ${SERVER_AWG_S3} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_S3} >= 15 )) && (( ${SERVER_AWG_S3} <= 150 )); do
		read -rp "Серверный AmneziaWG S3 [15-150]: " -e -i ${RANDOM_AWG_S3} SERVER_AWG_S3
	done
	until [[ ${SERVER_AWG_S4} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_S4} >= 15 )) && (( ${SERVER_AWG_S4} <= 150 )); do
		read -rp "Серверный AmneziaWG S4 [15-150]: " -e -i ${RANDOM_AWG_S4} SERVER_AWG_S4
	done
}

# Считывает одно значение заголовка, представленное либо в формате «lo-hi», либо в виде обычного числа. 
# Проверенный результат сохраняется в переменной, имя которой указано в третьем аргументе.
function readHRange() {
	local _prompt=$1
	local _default=$2
	local _varname=$3
	local _value=""
	while true; do
		read -rp "${_prompt}: " -e -i "${_default}" _value
		if [[ ${_value} =~ ^([0-9]+)-([0-9]+)$ ]] && (( ${BASH_REMATCH[1]} >= 1 )) && (( ${BASH_REMATCH[1]} <= ${BASH_REMATCH[2]} )); then
			printf -v "${_varname}" '%s-%s' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
			return 0
		elif [[ ${_value} =~ ^[0-9]+$ ]] && (( ${_value} >= 1 )); then
			printf -v "${_varname}" '%s' "${_value}"
			return 0
		fi
		answer_box "AmneziaWG требуется заголовок в формате lo-hi (lo <= hi) или одно число"
	done
}

# Четыре непересекающихся диапазона заголовков по умолчанию в диапазоне 5..2147483647.
function generateH1AndH2AndH3AndH4Ranges() {
	RANDOM_AWG_H1="1000000-1999999"
	RANDOM_AWG_H2="2000000-2999999"
	RANDOM_AWG_H3="3000000-3999999"
	RANDOM_AWG_H4="4000000-4999999"
}

# Разделите "lo-hi" или "value" на глобальные переменные H_LO и H_HI.
function headerBounds() {
	local _h=$1
	if [[ ${_h} =~ ^([0-9]+)-([0-9]+)$ ]]; then
		H_LO=${BASH_REMATCH[1]}
		H_HI=${BASH_REMATCH[2]}
	else
		H_LO=${_h}
		H_HI=${_h}
	fi
}

# Возвращает значение success (0), если любые два из четырех диапазонов заголовков пересекаются.
function headersOverlap() {
	local -a lo hi
	local i j
	headerBounds "${SERVER_AWG_H1}"
	lo[0]=${H_LO}; hi[0]=${H_HI}
	headerBounds "${SERVER_AWG_H2}"
	lo[1]=${H_LO}; hi[1]=${H_HI}
	headerBounds "${SERVER_AWG_H3}"
	lo[2]=${H_LO}; hi[2]=${H_HI}
	headerBounds "${SERVER_AWG_H4}"
	lo[3]=${H_LO}; hi[3]=${H_HI}
	for i in 0 1 2 3; do
		for j in 0 1 2 3; do
			if (( i < j )) && (( lo[i] <= hi[j] && lo[j] <= hi[i] )); then
				return 0
			fi
		done
	done
	return 1
}

function readH1AndH2AndH3AndH4Ranges() {
	readHRange "Серверный AmneziaWG H1 диапазон [lo-hi]" "${RANDOM_AWG_H1}" SERVER_AWG_H1
	readHRange "Серверный AmneziaWG H2 диапазон [lo-hi]" "${RANDOM_AWG_H2}" SERVER_AWG_H2
	readHRange "Серверный AmneziaWG H3 диапазон [lo-hi]" "${RANDOM_AWG_H3}" SERVER_AWG_H3
	readHRange "Серверный AmneziaWG H4 диапазон [lo-hi]" "${RANDOM_AWG_H4}" SERVER_AWG_H4
	while headersOverlap; do
		hdr "Для AmneziaWG диапазоны H1, H2, H3 и H4 не должны пересекаться"
		readHRange "Серверный AmneziaWG H1 диапазон [lo-hi]" "${SERVER_AWG_H1}" SERVER_AWG_H1
		readHRange "Серверный AmneziaWG H2 диапазон [lo-hi]" "${SERVER_AWG_H2}" SERVER_AWG_H2
		readHRange "Серверный AmneziaWG H3 диапазон [lo-hi]" "${SERVER_AWG_H3}" SERVER_AWG_H3
		readHRange "Серверный AmneziaWG H4 диапазон [lo-hi]" "${SERVER_AWG_H4}" SERVER_AWG_H4
	done
}

# ПРИМЕЧАНИЕ: сам ключ HeaderProtectionKey генерируется позже в
# installAmneziaWG, потому что инструмент "awg" еще не установлен на момент
# выполнения этих вопросов (если сгенерировать его сейчас, ключ будет пустым).
function readHeaderProtection() {
	SERVER_AWG_HEADER_PROTECTION="n"
	SERVER_AWG_HEADER_PROTECTION_KEY=""
	local _answer
	read -rp "Включить Header Protection на сервере AmneziaWG? [y/n]: " -e -i y _answer
	if [[ ${_answer,,} == "y" ]]; then
		SERVER_AWG_HEADER_PROTECTION="y"
	fi
}

function readRandomTrailers() {
	SERVER_AWG_RANDOM_TRAILERS="false"
	local _answer
	read -rp "Включить RandomTrailers на сервере AmneziaWG? [y/n]: " -e -i y _answer
	if [[ ${_answer,,} == "y" ]]; then
		SERVER_AWG_RANDOM_TRAILERS="true"
	fi
}

function readDisableCookies() {
	SERVER_AWG_DISABLE_COOKIES="false"
	local _answer
	read -rp "Выключить handshake Cookies на сервере AmneziaWG? [y/n]: " -e -i n _answer
	if [[ ${_answer,,} == "y" ]]; then
		SERVER_AWG_DISABLE_COOKIES="true"
	fi
}

function readContentPaddingAddition() {
	SERVER_AWG_CONTENT_PADDING=""
	local _value
	while true; do
		read -rp "Диапазон ContentPaddingAddition на сервере AmneziaWG [a-b, выключено если пусто]: " -e -i "" _value
		if [[ -z ${_value} ]]; then
			SERVER_AWG_CONTENT_PADDING=""
			return 0
		fi
		if [[ ${_value} =~ ^([0-9]+)-([0-9]+)$ ]] && (( ${BASH_REMATCH[1]} <= ${BASH_REMATCH[2]} )); then
			SERVER_AWG_CONTENT_PADDING="${BASH_REMATCH[1]}-${BASH_REMATCH[2]}"
			return 0
		fi
		answer_box "AmneziaWG требует ContentPaddingAddition вида a-b (a <= b) или пусто, чтобы выключить"
	done
}

# --- end AmneziaWG 3.1 helpers ---------------------------------------------

function installQuestions() {
	hdr "Установщик сервера AmneziaWG"
    answer_box "Прежде чем приступить к настройке, мне нужно задать вам несколько вопросов."
	answer_box "Вы можете оставить настройки по умолчанию и просто нажать Enter, если вас все устраивает.\n"

	# Определение внешнего IPv4 или IPv6 адреса и его предварительное заполнение для пользователя
	SERVER_PUB_IP=$(ip -4 addr | sed -ne 's|^.* inet \([^/]*\)/.* scope global.*$|\1|p' | awk '{print $1}' | head -1)
	if [[ -z ${SERVER_PUB_IP} ]]; then
		# Определить внешний IPv6-адрес
		SERVER_PUB_IP=$(ip -6 addr | sed -ne 's|^.* inet6 \([^/]*\)/.* scope global.*$|\1|p' | head -1)
	fi
	read -rp "Внешний IPv4 или IPv6 адрес или домен: " -e -i "${SERVER_PUB_IP}" SERVER_PUB_IP

	# Определить внешний интерфейс и выполнить предварительное заполнение для пользователя
	SERVER_NIC="$(ip -4 route ls | grep default | grep -Po '(?<=dev )(\S+)' | head -1)"
	until [[ ${SERVER_PUB_NIC} =~ ^[a-zA-Z0-9_]+$ ]]; do
		read -rp "Внешний интерфейс: " -e -i "${SERVER_NIC}" SERVER_PUB_NIC
	done

	until [[ ${SERVER_AWG_NIC} =~ ^[a-zA-Z0-9_]+$ && ${#SERVER_AWG_NIC} -lt 16 ]]; do
		read -rp "Имя интерфейса AmneziaWG: " -e -i awg0 SERVER_AWG_NIC
	done

	until [[ ${SERVER_AWG_IPV4} =~ ^([0-9]{1,3}\.){3} ]]; do
		read -rp "AmneziaWG IPv4 сервера: " -e -i 10.66.66.1 SERVER_AWG_IPV4
	done

	until [[ ${SERVER_AWG_IPV6} =~ ^([a-f0-9]{1,4}:){3,4}: ]]; do
		read -rp "AmneziaWG IPv6 сервера: " -e -i fd42:42:42::1 SERVER_AWG_IPV6
	done

	# Сгенерировать случайное число в диапазоне частных портов
	RANDOM_PORT=$(shuf -i49152-65535 -n1)
	until [[ ${SERVER_PORT} =~ ^[0-9]+$ ]] && [ "${SERVER_PORT}" -ge 1 ] && [ "${SERVER_PORT}" -le 65535 ]; do
		read -rp "AmneziaWG порт сервера [1-65535]: " -e -i "${RANDOM_PORT}" SERVER_PORT
	done

	# Adguard DNS по умолчанию
	until [[ ${CLIENT_DNS_1} =~ ^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$ ]]; do
		read -rp "Первый DNS resolver для клиентов: " -e -i 1.1.1.1 CLIENT_DNS_1
	done
	until [[ ${CLIENT_DNS_2} =~ ^((25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)\.){3}(25[0-5]|2[0-4][0-9]|[01]?[0-9][0-9]?)$ ]]; do
		read -rp "Второй DNS resolver для клиентов (опционально): " -e -i 1.0.0.1 CLIENT_DNS_2
		if [[ ${CLIENT_DNS_2} == "" ]]; then
			CLIENT_DNS_2="${CLIENT_DNS_1}"
		fi
	done

	until [[ ${ALLOWED_IPS} =~ ^.+$ ]]; do
		log "\nAmneziaWG использует параметр AllowedIPs для определения того, какие данные маршрутизируются через VPN."
		read -rp "Allowed IPs list для сгенерированных клиентов (оставьте значение по умолчанию для маршрутизации всех адресов): " -e -i '0.0.0.0/0,::/0' ALLOWED_IPS
		if [[ ${ALLOWED_IPS} == "" ]]; then
			ALLOWED_IPS="0.0.0.0/0,::/0"
		fi
	done

	# Jc
	RANDOM_AWG_JC=$(shuf -i3-10 -n1)
	until [[ ${SERVER_AWG_JC} =~ ^[0-9]+$ ]] && (( ${SERVER_AWG_JC} >= 1 )) && (( ${SERVER_AWG_JC} <= 128 )); do
		read -rp "Server AmneziaWG Jc [1-128]: " -e -i ${RANDOM_AWG_JC} SERVER_AWG_JC
	done

	# Jmin && Jmax
	readJminAndJmax
	until [ "${SERVER_AWG_JMIN}" -le "${SERVER_AWG_JMAX}" ]; do
		echo "AmneziaWG require Jmin < Jmax"
		readJminAndJmax
	done

	# S1 && S2
	generateS1AndS2
	while (( ${RANDOM_AWG_S1} + 56 == ${RANDOM_AWG_S2} )); do
		generateS1AndS2
	done
	readS1AndS2
	while (( ${SERVER_AWG_S1} + 56 == ${SERVER_AWG_S2} )); do
		echo "AmneziaWG require S1 + 56 <> S2"
		readS1AndS2
	done

	# H1 && H2 && H3 && H4 (и дополнительные параметры AWG 3.1)
	if [[ ${AWG_VERSION} -eq 3 ]]; then
		# AWG 3.1: заголовки представляют собой диапазоны и не должны пересекаться
		generateH1AndH2AndH3AndH4Ranges
		readH1AndH2AndH3AndH4Ranges

		# S3 && S4 (cookie / заполнение транспортных сообщений)
		generateS3AndS4
		readS3AndS4

		# Header Protection (требуется S1-S4 >= 12, гарантировано подсказками S)
		readHeaderProtection

		# RandomTrailers / DisableCookies / ContentPaddingAddition
		readRandomTrailers
		readDisableCookies
		readContentPaddingAddition
	else
		generateH1AndH2AndH3AndH4
		while (( ${RANDOM_AWG_H1} == ${RANDOM_AWG_H2} )) || (( ${RANDOM_AWG_H1} == ${RANDOM_AWG_H3} )) || (( ${RANDOM_AWG_H1} == ${RANDOM_AWG_H4} )) || (( ${RANDOM_AWG_H2} == ${RANDOM_AWG_H3} )) || (( ${RANDOM_AWG_H2} == ${RANDOM_AWG_H4} )) || (( ${RANDOM_AWG_H3} == ${RANDOM_AWG_H4} )); do
			generateH1AndH2AndH3AndH4
		done
		readH1AndH2AndH3AndH4
		while (( ${SERVER_AWG_H1} == ${SERVER_AWG_H2} )) || (( ${SERVER_AWG_H1} == ${SERVER_AWG_H3} )) || (( ${SERVER_AWG_H1} == ${SERVER_AWG_H4} )) || (( ${SERVER_AWG_H2} == ${SERVER_AWG_H3} )) || (( ${SERVER_AWG_H2} == ${SERVER_AWG_H4} )) || (( ${SERVER_AWG_H3} == ${SERVER_AWG_H4} )); do
			log "AmneziaWG требует, чтобы H1, H2, H3 и H4 были разными"
			readH1AndH2AndH3AndH4
		done
	fi

	echo ""
	log "Хорошо, это все, что мне было нужно. Теперь мы готовы настроить ваш сервер AmneziaWG."
    log "По завершении установки вы сможете создать клиент."
	read -n1 -r -p "Press any key to continue..."
}

# Дальше была установка модуля ядра. Вынесена в отдельный скрипт.

##################################################################################################################
#-> Агенту: Думаю, что на этоим всё пока с инсталлятором, есть два пути для модуля. Ниже уже конфиг, это отдельно.
# Поэтому всё из шапки, что не нужно выше, переноси под этот комментарий, функции/общие динамические и статические
# переменные тоже, я их разделю и ниже будет уже скрипт по установке awg-quick управляемого сервера.
# Даже ещё не уверен каким путём пойти, ведь я решил адаптировать awg-toolza, значит инсталлятор нужен там.
# Так что не переноси ничего, то что ниже, я потом отрежу. Единственное что, функция выше, не закрыта.
# Поэтому проверь, чего возможно не хватает для корректного завершения работы скрипта.
# Оптимизации у нас есть в отдельном скрипте, но их запускать рано, пока нет awg интерфейсов.
# Поэтому игнорируй оптимизации и всякие sysctl форвардинги. Единственное что, kmod должен попасть в автозагрузку.
##################################################################################################################


	SERVER_AWG_CONF="${AMNEZIAWG_DIR}/${SERVER_AWG_NIC}.conf"

	SERVER_PRIV_KEY=$(awg genkey)
	SERVER_PUB_KEY=$(echo "${SERVER_PRIV_KEY}" | awg pubkey)

	# Для AWG 3.1 HeaderProtectionKey требуется (уже установленный) инструмент awg, поэтому
	# он генерируется здесь, а не во время установки.
	if [[ ${AWG_VERSION} -eq 3 && ${SERVER_AWG_HEADER_PROTECTION} == "y" ]]; then
		SERVER_AWG_HEADER_PROTECTION_KEY=$(awg genkey)
	fi

	# Save WireGuard settings
	echo "AWG_VERSION=${AWG_VERSION}
SERVER_PUB_IP=${SERVER_PUB_IP}
SERVER_PUB_NIC=${SERVER_PUB_NIC}
SERVER_AWG_NIC=${SERVER_AWG_NIC}
SERVER_AWG_IPV4=${SERVER_AWG_IPV4}
SERVER_AWG_IPV6=${SERVER_AWG_IPV6}
SERVER_PORT=${SERVER_PORT}
SERVER_PRIV_KEY=${SERVER_PRIV_KEY}
SERVER_PUB_KEY=${SERVER_PUB_KEY}
CLIENT_DNS_1=${CLIENT_DNS_1}
CLIENT_DNS_2=${CLIENT_DNS_2}
ALLOWED_IPS=${ALLOWED_IPS}
SERVER_AWG_JC=${SERVER_AWG_JC}
SERVER_AWG_JMIN=${SERVER_AWG_JMIN}
SERVER_AWG_JMAX=${SERVER_AWG_JMAX}
SERVER_AWG_S1=${SERVER_AWG_S1}
SERVER_AWG_S2=${SERVER_AWG_S2}
SERVER_AWG_H1=${SERVER_AWG_H1}
SERVER_AWG_H2=${SERVER_AWG_H2}
SERVER_AWG_H3=${SERVER_AWG_H3}
SERVER_AWG_H4=${SERVER_AWG_H4}" >"${AMNEZIAWG_DIR}/params"

	if [[ ${AWG_VERSION} -eq 3 ]]; then
		echo "SERVER_AWG_S3=${SERVER_AWG_S3}
SERVER_AWG_S4=${SERVER_AWG_S4}
SERVER_AWG_HEADER_PROTECTION=${SERVER_AWG_HEADER_PROTECTION}
SERVER_AWG_HEADER_PROTECTION_KEY=${SERVER_AWG_HEADER_PROTECTION_KEY}
SERVER_AWG_RANDOM_TRAILERS=${SERVER_AWG_RANDOM_TRAILERS}
SERVER_AWG_DISABLE_COOKIES=${SERVER_AWG_DISABLE_COOKIES}
SERVER_AWG_CONTENT_PADDING=${SERVER_AWG_CONTENT_PADDING}" >>"${AMNEZIAWG_DIR}/params"
	fi

	# Добавляем серверный интерфейс
	echo "[Interface]
Address = ${SERVER_AWG_IPV4}/24,${SERVER_AWG_IPV6}/64
ListenPort = ${SERVER_PORT}
PrivateKey = ${SERVER_PRIV_KEY}
Jc = ${SERVER_AWG_JC}
Jmin = ${SERVER_AWG_JMIN}
Jmax = ${SERVER_AWG_JMAX}
S1 = ${SERVER_AWG_S1}
S2 = ${SERVER_AWG_S2}
H1 = ${SERVER_AWG_H1}
H2 = ${SERVER_AWG_H2}
H3 = ${SERVER_AWG_H3}
H4 = ${SERVER_AWG_H4}" >"${SERVER_AWG_CONF}"

	if [[ ${AWG_VERSION} -eq 3 ]]; then
		{
			echo "S3 = ${SERVER_AWG_S3}"
			echo "S4 = ${SERVER_AWG_S4}"
			if [[ ${SERVER_AWG_HEADER_PROTECTION} == "y" && -n ${SERVER_AWG_HEADER_PROTECTION_KEY} ]]; then
				echo "HeaderProtectionKey = ${SERVER_AWG_HEADER_PROTECTION_KEY}"
			fi
			if [[ ${SERVER_AWG_RANDOM_TRAILERS} == "true" ]]; then
				echo "RandomTrailers = on"
			fi
			if [[ ${SERVER_AWG_DISABLE_COOKIES} == "true" ]]; then
				echo "DisableCookies = on"
			fi
			if [[ -n ${SERVER_AWG_CONTENT_PADDING} ]]; then
				echo "ContentPaddingAddition = ${SERVER_AWG_CONTENT_PADDING}"
			fi
		} >>"${SERVER_AWG_CONF}"
	fi

	if pgrep firewalld; then
		FIREWALLD_IPV4_ADDRESS=$(echo "${SERVER_AWG_IPV4}" | cut -d"." -f1-3)".0"
		FIREWALLD_IPV6_ADDRESS=$(echo "${SERVER_AWG_IPV6}" | sed 's/:[^:]*$/:0/')
#		echo "PostUp = firewall-cmd --add-port ${SERVER_PORT}/udp && firewall-cmd --add-rich-rule='rule family=ipv4 source address=${FIREWALLD_IPV4_ADDRESS}/24 masquerade' && firewall-cmd --add-rich-rule='rule family=ipv6 source address=${FIREWALLD_IPV6_ADDRESS}/24 masquerade'
#PostDown = firewall-cmd --remove-port ${SERVER_PORT}/udp && firewall-cmd --remove-rich-rule='rule family=ipv4 source address=${FIREWALLD_IPV4_ADDRESS}/24 masquerade' && firewall-cmd --remove-rich-rule='rule family=ipv6 source address=${FIREWALLD_IPV6_ADDRESS}/24 masquerade'" >>"${SERVER_AWG_CONF}"
        echo "PostUp = ${SCRIPTS_DIR}/action.sh up 
PostDown = ${SCRIPTS_DIR}/action.sh down " >>"${SERVER_AWG_CONF}"
	else
		echo "PostUp = iptables -I INPUT -p udp --dport ${SERVER_PORT} -j ACCEPT
PostUp = iptables -I FORWARD -i ${SERVER_PUB_NIC} -o ${SERVER_AWG_NIC} -j ACCEPT
PostUp = iptables -I FORWARD -i ${SERVER_AWG_NIC} -j ACCEPT
PostUp = iptables -t nat -A POSTROUTING -o ${SERVER_PUB_NIC} -j MASQUERADE
PostUp = ip6tables -I INPUT -p udp --dport ${SERVER_PORT} -j ACCEPT
PostUp = ip6tables -I FORWARD -i ${SERVER_PUB_NIC} -o ${SERVER_AWG_NIC} -j ACCEPT
PostUp = ip6tables -I FORWARD -i ${SERVER_AWG_NIC} -j ACCEPT
PostUp = ip6tables -t nat -A POSTROUTING -o ${SERVER_PUB_NIC} -j MASQUERADE
PostDown = iptables -D INPUT -p udp --dport ${SERVER_PORT} -j ACCEPT
PostDown = iptables -D FORWARD -i ${SERVER_PUB_NIC} -o ${SERVER_AWG_NIC} -j ACCEPT
PostDown = iptables -D FORWARD -i ${SERVER_AWG_NIC} -j ACCEPT
PostDown = iptables -t nat -D POSTROUTING -o ${SERVER_PUB_NIC} -j MASQUERADE
PostDown = ip6tables -D INPUT -p udp --dport ${SERVER_PORT} -j ACCEPT
PostDown = ip6tables -D FORWARD -i ${SERVER_PUB_NIC} -o ${SERVER_AWG_NIC} -j ACCEPT
PostDown = ip6tables -D FORWARD -i ${SERVER_AWG_NIC} -j ACCEPT
PostDown = ip6tables -t nat -D POSTROUTING -o ${SERVER_PUB_NIC} -j MASQUERADE" >>"${SERVER_AWG_CONF}"
	fi

	# Enable routing on the server
	echo "net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1" >/etc/sysctl.d/awg.conf

	sysctl --system

	systemctl start "awg-quick@${SERVER_AWG_NIC}"
	systemctl enable "awg-quick@${SERVER_AWG_NIC}"

	newClient
	echo -e "${GREEN}If you want to add more clients, you simply need to run this script another time!${NC}"

	# Check if AmneziaWG is running
	systemctl is-active --quiet "awg-quick@${SERVER_AWG_NIC}"
	AWG_RUNNING=$?

	# AmneziaWG might not work if we updated the kernel. Tell the user to reboot
	if [[ ${AWG_RUNNING} -ne 0 ]]; then
		echo -e "\n${RED}WARNING: AmneziaWG does not seem to be running.${NC}"
		echo -e "${ORANGE}You can check if AmneziaWG is running with: systemctl status awg-quick@${SERVER_AWG_NIC}${NC}"
		echo -e "${ORANGE}If you get something like \"Cannot find device ${SERVER_AWG_NIC}\", please reboot!${NC}"
	else # AmneziaWG is running
		echo -e "\n${GREEN}AmneziaWG is running.${NC}"
		echo -e "${GREEN}You can check the status of AmneziaWG with: systemctl status awg-quick@${SERVER_AWG_NIC}\n\n${NC}"
		echo -e "${ORANGE}If you don't have internet connectivity from your client, try to reboot the server.${NC}"
	fi
}

function newClient() {
	# If SERVER_PUB_IP is IPv6, add brackets if missing
	if [[ ${SERVER_PUB_IP} =~ .*:.* ]]; then
		if [[ ${SERVER_PUB_IP} != *"["* ]] || [[ ${SERVER_PUB_IP} != *"]"* ]]; then
			SERVER_PUB_IP="[${SERVER_PUB_IP}]"
		fi
	fi
	ENDPOINT="${SERVER_PUB_IP}:${SERVER_PORT}"

	echo ""
	echo "Client configuration"
	echo ""
	echo "The client name must consist of alphanumeric character(s). It may also include underscores or dashes and can't exceed 15 chars."

	until [[ ${CLIENT_NAME} =~ ^[a-zA-Z0-9_-]+$ && ${CLIENT_EXISTS} == '0' && ${#CLIENT_NAME} -lt 16 ]]; do
		read -rp "Client name: " -e CLIENT_NAME
		CLIENT_EXISTS=$(grep -c -E "^### Client ${CLIENT_NAME}\$" "${SERVER_AWG_CONF}")

		if [[ ${CLIENT_EXISTS} != 0 ]]; then
			echo ""
			echo -e "${ORANGE}A client with the specified name was already created, please choose another name.${NC}"
			echo ""
		fi
	done

	for DOT_IP in {2..254}; do
		DOT_EXISTS=$(grep -c "${SERVER_AWG_IPV4::-1}${DOT_IP}" "${SERVER_AWG_CONF}")
		if [[ ${DOT_EXISTS} == '0' ]]; then
			break
		fi
	done

	if [[ ${DOT_EXISTS} == '1' ]]; then
		echo ""
		echo "The subnet configured supports only 253 clients."
		exit 1
	fi

	BASE_IP=$(echo "$SERVER_AWG_IPV4" | awk -F '.' '{ print $1"."$2"."$3 }')
	until [[ ${IPV4_EXISTS} == '0' ]]; do
		read -rp "Client AmneziaWG IPv4: ${BASE_IP}." -e -i "${DOT_IP}" DOT_IP
		CLIENT_AWG_IPV4="${BASE_IP}.${DOT_IP}"
		IPV4_EXISTS=$(grep -c "$CLIENT_AWG_IPV4/32" "${SERVER_AWG_CONF}")

		if [[ ${IPV4_EXISTS} != 0 ]]; then
			echo ""
			echo -e "${ORANGE}A client with the specified IPv4 was already created, please choose another IPv4.${NC}"
			echo ""
		fi
	done

	BASE_IP=$(echo "$SERVER_AWG_IPV6" | awk -F '::' '{ print $1 }')
	until [[ ${IPV6_EXISTS} == '0' ]]; do
		read -rp "Client AmneziaWG IPv6: ${BASE_IP}::" -e -i "${DOT_IP}" DOT_IP
		CLIENT_AWG_IPV6="${BASE_IP}::${DOT_IP}"
		IPV6_EXISTS=$(grep -c "${CLIENT_AWG_IPV6}/128" "${SERVER_AWG_CONF}")

		if [[ ${IPV6_EXISTS} != 0 ]]; then
			echo ""
			echo -e "${ORANGE}A client with the specified IPv6 was already created, please choose another IPv6.${NC}"
			echo ""
		fi
	done

	# Generate key pair for the client
	CLIENT_PRIV_KEY=$(awg genkey)
	CLIENT_PUB_KEY=$(echo "${CLIENT_PRIV_KEY}" | awg pubkey)
	CLIENT_PRE_SHARED_KEY=$(awg genpsk)

	HOME_DIR=$(getHomeDirForClient "${CLIENT_NAME}")

	# Build the extra client-side AWG 3.1 lines (mirror of the server config)
	CLIENT_AWG_EXTRA_LINES=""
	if [[ ${AWG_VERSION} -eq 3 ]]; then
		CLIENT_AWG_EXTRA_LINES="
S3 = ${SERVER_AWG_S3}
S4 = ${SERVER_AWG_S4}"
		if [[ ${SERVER_AWG_HEADER_PROTECTION} == "y" && -n ${SERVER_AWG_HEADER_PROTECTION_KEY} ]]; then
			CLIENT_AWG_EXTRA_LINES="${CLIENT_AWG_EXTRA_LINES}
HeaderProtectionKey = ${SERVER_AWG_HEADER_PROTECTION_KEY}"
		fi
		if [[ ${SERVER_AWG_RANDOM_TRAILERS} == "true" ]]; then
			CLIENT_AWG_EXTRA_LINES="${CLIENT_AWG_EXTRA_LINES}
RandomTrailers = on"
		fi
		if [[ ${SERVER_AWG_DISABLE_COOKIES} == "true" ]]; then
			CLIENT_AWG_EXTRA_LINES="${CLIENT_AWG_EXTRA_LINES}
DisableCookies = on"
		fi
		if [[ -n ${SERVER_AWG_CONTENT_PADDING} ]]; then
			CLIENT_AWG_EXTRA_LINES="${CLIENT_AWG_EXTRA_LINES}
ContentPaddingAddition = ${SERVER_AWG_CONTENT_PADDING}"
		fi
	fi

	# Create client file and add the server as a peer
	echo "[Interface]
PrivateKey = ${CLIENT_PRIV_KEY}
Address = ${CLIENT_AWG_IPV4}/32,${CLIENT_AWG_IPV6}/128
DNS = ${CLIENT_DNS_1},${CLIENT_DNS_2}
Jc = ${SERVER_AWG_JC}
Jmin = ${SERVER_AWG_JMIN}
Jmax = ${SERVER_AWG_JMAX}
S1 = ${SERVER_AWG_S1}
S2 = ${SERVER_AWG_S2}
H1 = ${SERVER_AWG_H1}
H2 = ${SERVER_AWG_H2}
H3 = ${SERVER_AWG_H3}
H4 = ${SERVER_AWG_H4}${CLIENT_AWG_EXTRA_LINES}

[Peer]
PublicKey = ${SERVER_PUB_KEY}
PresharedKey = ${CLIENT_PRE_SHARED_KEY}
Endpoint = ${ENDPOINT}
AllowedIPs = ${ALLOWED_IPS}" >"${HOME_DIR}/${SERVER_AWG_NIC}-client-${CLIENT_NAME}.conf"

	# Add the client as a peer to the server
	echo -e "\n### Client ${CLIENT_NAME}
[Peer]
PublicKey = ${CLIENT_PUB_KEY}
PresharedKey = ${CLIENT_PRE_SHARED_KEY}
AllowedIPs = ${CLIENT_AWG_IPV4}/32,${CLIENT_AWG_IPV6}/128" >>"${SERVER_AWG_CONF}"

	awg syncconf "${SERVER_AWG_NIC}" <(awg-quick strip "${SERVER_AWG_NIC}")

	# Generate QR code if qrencode is installed
	if command -v qrencode &>/dev/null; then
		echo -e "${GREEN}\nHere is your client config file as a QR Code:\n${NC}"
		qrencode -t ansiutf8 -l L <"${HOME_DIR}/${SERVER_AWG_NIC}-client-${CLIENT_NAME}.conf"
		echo ""
	fi

	echo -e "${GREEN}Your client config file is in ${HOME_DIR}/${SERVER_AWG_NIC}-client-${CLIENT_NAME}.conf${NC}"
}

function listClients() {
	NUMBER_OF_CLIENTS=$(grep -c -E "^### Client" "${SERVER_AWG_CONF}")
	if [[ ${NUMBER_OF_CLIENTS} -eq 0 ]]; then
		echo ""
		echo "You have no existing clients!"
		exit 1
	fi

	grep -E "^### Client" "${SERVER_AWG_CONF}" | cut -d ' ' -f 3 | nl -s ') '
}

function revokeClient() {
	NUMBER_OF_CLIENTS=$(grep -c -E "^### Client" "${SERVER_AWG_CONF}")
	if [[ ${NUMBER_OF_CLIENTS} == '0' ]]; then
		echo ""
		echo "You have no existing clients!"
		exit 1
	fi

	echo ""
	echo "Select the existing client you want to revoke"
	grep -E "^### Client" "${SERVER_AWG_CONF}" | cut -d ' ' -f 3 | nl -s ') '
	until [[ ${CLIENT_NUMBER} -ge 1 && ${CLIENT_NUMBER} -le ${NUMBER_OF_CLIENTS} ]]; do
		if [[ ${CLIENT_NUMBER} == '1' ]]; then
			read -rp "Select one client [1]: " CLIENT_NUMBER
		else
			read -rp "Select one client [1-${NUMBER_OF_CLIENTS}]: " CLIENT_NUMBER
		fi
	done

	# match the selected number to a client name
	CLIENT_NAME=$(grep -E "^### Client" "${SERVER_AWG_CONF}" | cut -d ' ' -f 3 | sed -n "${CLIENT_NUMBER}"p)

	# remove [Peer] block matching $CLIENT_NAME
	sed -i "/^### Client ${CLIENT_NAME}\$/,/^$/d" "${SERVER_AWG_CONF}"

	# remove generated client file
	HOME_DIR=$(getHomeDirForClient "${CLIENT_NAME}")
	rm -f "${HOME_DIR}/${SERVER_AWG_NIC}-client-${CLIENT_NAME}.conf"

	# restart AmneziaWG to apply changes
	awg syncconf "${SERVER_AWG_NIC}" <(awg-quick strip "${SERVER_AWG_NIC}")
}

function uninstallAmneziaWG() {
	echo ""
	echo -e "\n${RED}WARNING: This will uninstall AmneziaWG and remove all the configuration files!${NC}"
	echo -e "${ORANGE}Please backup the /etc/amnezia/amneziawg directory if you want to keep your configuration files.\n${NC}"
	read -rp "Do you really want to remove AmneziaWG? [y/n]: " -e REMOVE
	REMOVE=${REMOVE:-n}
	if [[ $REMOVE == 'y' ]]; then
		checkOS

		systemctl stop "awg-quick@${SERVER_AWG_NIC}"
		systemctl disable "awg-quick@${SERVER_AWG_NIC}"

		# Disable routing
		rm -f /etc/sysctl.d/awg.conf
		sysctl --system

		# Remove config files
		rm -rf ${AMNEZIAWG_DIR}/*

		if [[ ${OS} == 'ubuntu' ]]; then
			apt remove -y amneziawg amneziawg-tools
			add-apt-repository -ry ppa:amnezia/ppa
			if [[ -e /etc/apt/sources.list.d/ubuntu.sources ]]; then
				rm -f /etc/apt/sources.list.d/amneziawg.sources
			else
				rm -f /etc/apt/sources.list.d/amneziawg.sources.list
			fi
		elif [[ ${OS} == 'debian' ]]; then
			apt-get remove -y amneziawg amneziawg-tools
			rm -f /etc/apt/sources.list.d/amneziawg.sources.list
			apt-key del 57290828
			apt update
		elif [[ ${OS} == 'fedora' ]]; then
			amnezia_rpms="(rpm -qa | grep kmod | grep amneziawg)"
			dnf remove -y $amnezia_rpms
			dnf copr disable -y tigro/amneziawg
		elif [[ ${OS} == 'centos' ]] || [[ ${OS} == 'almalinux' ]] || [[ ${OS} == 'rocky' ]]; then
			dnf remove -y kmod-amneziawg amneziawg-tools
			dnf copr disable -y tigro/amneziawg
		fi

		# Check if AmneziaWG is running
		systemctl is-active --quiet "awg-quick@${SERVER_AWG_NIC}"
		AWG_RUNNING=$?

		if [[ ${AWG_RUNNING} -eq 0 ]]; then
			echo "AmneziaWG failed to uninstall properly."
			exit 1
		else
			echo "AmneziaWG uninstalled successfully."
			exit 0
		fi
	else
		echo ""
		echo "Removal aborted!"
	fi
}

function loadParams() {
	source "${AMNEZIAWG_DIR}/params"
	# Older params files have no version field: treat them as legacy AWG 2.0
	AWG_VERSION=${AWG_VERSION:-2}
	SERVER_AWG_CONF="${AMNEZIAWG_DIR}/${SERVER_AWG_NIC}.conf"
}

function manageMenu() {
	echo "AmneziaWG server installer (https://github.com/varckin/amneziawg-install)"
	echo ""
	echo "It looks like AmneziaWG is already installed."
	echo ""
	echo "What do you want to do?"
	echo "   1) Add a new user"
	echo "   2) List all users"
	echo "   3) Revoke existing user"
	echo "   4) Uninstall AmneziaWG"
	echo "   5) Exit"
	until [[ ${MENU_OPTION} =~ ^[1-5]$ ]]; do
		read -rp "Select an option [1-5]: " MENU_OPTION
	done
	case "${MENU_OPTION}" in
	1)
		newClient
		;;
	2)
		listClients
		;;
	3)
		revokeClient
		;;
	4)
		uninstallAmneziaWG
		;;
	5)
		exit 0
		;;
	esac
}

# Check for root, virt, OS...
initialCheck

# Check if AmneziaWG is already installed and load params
if [[ -e "${AMNEZIAWG_DIR}/params" ]]; then
	loadParams
	manageMenu
else
	# Debian/Ubuntu keep the legacy AWG 2.0 config format. The RHEL family
	# (Fedora, CentOS, AlmaLinux, Rocky) defaults to AWG 3.1 unless --awg2.
	if [[ ${OS} == "debian" || ${OS} == "ubuntu" ]] || [[ ${AWG2} -eq 1 ]]; then
		AWG_VERSION=2
	else
		AWG_VERSION=3
	fi
	installAmneziaWG
fi
