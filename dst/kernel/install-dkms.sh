#!/usr/bin/env bash

# AmneziaWG (VDS) — установка зависимостей и модуля ядра.
# Работает автономно на чистой машине:
#   curl -fsSL <url>/setup.sh -o setup.sh && bash setup.sh -t v<версия>-vds -y
#
# Режимы:
#   (без флагов)   в репозитории: зависимости + готовый пакет (copr);
#                  standalone: сборка из скачанного дерева (см. -t)
#   -l             сборка из локального дерева (src/ рядом с этим скриптом)
#   -d             только зависимости
#   -k <ver>       целевое ядро, напр. 6.12.0-281.el10.x86_64
#                  (пустое значение или без флага = самое свежее из /lib/modules,
#                   в CI это обязательно: uname -r показывает ядро хоста, не контейнера)
#   -y             не спрашивать подтверждений
#   -s             тихая установка: не трогать сеть и сервисы (безопасно для CI)
#   -t <ref>       ref для standalone: тег v*-vds или ветка
#                  (master/stable/testing-*; по умолчанию master)
#   --prebuilt     принудительно готовый пакет (апстрим из copr, БЕЗ правок VDS)
#   --remove       удалить модуль (DKMS) и запись автозагрузки

set -euo pipefail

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
VERSION="v0.0.1"
AUTO=0
DEF_OK_RE="true|success|^0$"
DEF_FAIL_RE="false|Error|^1$"
OUT=""      # вывод последней команды из overlay_cmd
RC=0        # реальный код последней команды из overlay_cmd

LOCAL_BUILD=0; DEPS_ONLY=0; AUTO=0; QUIET=0; FORCE_PREBUILT=0; REMOVE=0

KERNEL=""
MODULE_NAME="amneziawg"
amf="/etc/modules-load.d/${MODULE_NAME}.conf"
STANDALONE=0
REF_EXPLICIT=0
REPO_URL="https://github.com/vados-dev/amneziawg-linux-kernel-module-vds"
# Ref для standalone-установки: тег v*-vds, ветка master/stable/testing-<ver>-vds.
# Влияет только когда скрипт запущен вне репозитория.
REF="${REF:-master}"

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

usage() { sed -n '2,19p' "${SELF}" | sed 's/^# \{0,1\}//'; }

while [ $# -gt 0 ]; do
  case "$1" in
    -l) LOCAL_BUILD=1 ;;
    -d) DEPS_ONLY=1 ;;
    -y) AUTO=1 ;;
    -s) QUIET=1 ;;
    -k)
      [ $# -ge 2 ] || { err "флаг -k требует значение"; usage; exit 2; }
      KERNEL="$2"
      shift ;;
    --prebuilt) FORCE_PREBUILT=1 ;;
    --remove) REMOVE=1 ;;
    -t)
      [ $# -ge 2 ] || { err "флаг -t требует значение"; usage; exit 2; }
      REF="$2"
      REF_EXPLICIT=1
      shift ;;
    --ref)
      [ $# -ge 2 ] || { err "флаг --ref требует значение"; usage; exit 2; }
      REF="$2"
      REF_EXPLICIT=1
      shift ;;
    -h|--help) usage; exit 0 ;;
    *) err "неизвестный аргумент: $1"; usage; exit 2 ;;
  esac
  shift
done

# --- Локация: репозиторий или standalone? ---
# Скрипт скачан отдельно (curl/wget), если рядом с ним нет src/.
# Тогда тянем тарбол нужного рефа во временную папку и работаем оттуда;
# исходники всё равно переезжают в /usr/src/<MODULE>-<ver> через dkms-install,
# поэтому временную папку можно смело удалять по завершении (trap EXIT).
REPO_ROOT=""
if [ "$REMOVE" = "1" ]; then
  # Случай 1: запрошено удаление (--remove). Дерево исходников не нужно,
  # REPO_ROOT остаётся пустым — ничего не делаем.
  :
elif [ -d "${PARENT_DIR}/src" ]; then
  # Случай 2: скрипт лежит в репозитории (рядом есть src/).
  # Дерево уже на диске — просто запоминаем его путь.
  REPO_ROOT="${PARENT_DIR}"
else
  # Случай 3: скрипт скачан отдельно, исходников рядом нет.
  STANDALONE=1
  if [ "$REF_EXPLICIT" = "0" ]; then
    log "Ref не задан явно (-t) — использую master по умолчанию."
    warn "Если этот setup.sh скачан с тега, передайте -t v<версия>-vds, чтобы версии совпали."
  fi
  log "Standalone-режим: скачиваю дерево для ref '${REF}'"
  case "${REF}" in
    master|stable|testing-*)
      tarball_url="${REPO_URL}/archive/refs/heads/${REF}.tar.gz"
      ;;
    v*-vds)
      tarball_url="${REPO_URL}/archive/refs/tags/${REF}.tar.gz"
      ;;
    *)
      die "Неизвестный ref '${REF}': теги v<версия>-vds, ветки master/stable/testing-<версия>-vds"
      ;;
  esac
  REPO_ROOT="$(mktemp -d -t amneziawg-src-XXXXXX)"
  trap 'rm -rf "${REPO_ROOT}"' EXIT
  if ! curl -fsSL "${tarball_url}" | tar -xz -C "${REPO_ROOT}" --strip-components=1; then
    die "Не удалось скачать дерево для ref '${REF}' — проверьте имя (теги: v<версия>-vds)"
  fi
  log "Дерево скачано: ${REPO_ROOT}"

  # Контроль рассинхрона: для тега версия в дереве обязана совпадать с ref.
  if case "${REF}" in v*-vds) true ;; *) false ;; esac; then
    cur="$(tr -d '[:space:]' < "${REPO_ROOT}/internal/config/current" 2>/dev/null || true)"
    expected="${REF#v}"
    if [ -n "$cur" ] && [ "$cur" != "$expected" ]; then
      die "Рассинхрон: ref '${REF}', а версия в дереве '${cur}' — сообщите об этом"
    fi
  fi
fi

# Резолв целевого ядра. Пустое -k = самое свежее установленное ядро.
# Источник истины — /lib/modules, а не uname -r: внутри контейнера uname
# показывает ядро хоста-раннера (Ubuntu), а не ядро, установленное в образе.
# В выборку идут только директории: файлы и symlinks (вроде «current»)
# в сортировку не попадают и не могут сбить выбор.
if [ -z "$KERNEL" ]; then
  if [ -d /lib/modules ] && [ -n "$(ls -d /lib/modules/*/ 2>/dev/null)" ]; then
    KERNEL="$(for d in /lib/modules/*/; do basename "$d"; done | sort -V | tail -n1)"
  else
    KERNEL="$(uname -r)"
  fi
fi
if [ ! -d "/lib/modules/$KERNEL" ]; then
  die "Ядро $KERNEL не установлено (/lib/modules/$KERNEL отсутствует); доступно: $(ls -1 /lib/modules 2>/dev/null | tr '\n' ' ')"
fi
log "Целевое ядро: $KERNEL"

#-> Агенту: confirm проверить, я заменил функцию выше, использовать её, а не эту.
#
confirm() {
  [ "$AUTO" = "1" ] && return 0
  [ -t 0 ] || die "Нет интерактивного терминала — используйте -y"
  read -r -p "$1 [y/N] " a; [ "$a" = "y" ] || die "Отменено пользователем"
}

isRoot() { [[ "$EUID" -ne 0 ]] > /dev/null 2>&1 && die "Запустите от root: sudo bash $0!"; }

checkVirt() {
	[ "$(systemd-detect-virt)" != "openvz" ] 2>/dev/null || die "OpenVZ не поддерживается"
	if [ "$(systemd-detect-virt)" == "lxc" ]; then
    err "LXC не поддерживается (пока)."
		die "Технически WireGuard может работать в контейнере LXC,\n \
    но модуль ядра должен быть установлен на хосте,\n \
    контейнер должен быть запущен с определенными параметрами\n \
		и в контейнере должны быть установлены только инструменты"
	fi
}

#-> Агенту: это то что было для dkms.
# Ещё ниже новые функции, сам реши как их модернизировать и использовать.
# Помним, что CentOS kmod нельзя!
#
#detect_os() {
#  [ -r /etc/os-release ] || die "Нет /etc/os-release — не могу определить ОС"
#  # shellcheck disable=SC1091
#  . /etc/os-release
#  case "${ID:-unknown}" in
#    debian|ubuntu|linuxmint|raspbian) PKG=apt ;;
#    rhel|centos|rocky|almalinux|fedora|ol|sangoma) PKG=dnf ;;
#    *) die "Неподдерживаемая ОС: ${ID:-unknown}" ;;
#  esac
#  log "ОС: ${PRETTY_NAME:-$ID}, пакетный менеджер: $PKG"
#}

#-> Агенту: здесь я так и не добился адекватного OS_CODENAME от Centos, поэтому просто не использовал эту функцию.
detect_os() {
  [[ -n "$OS_ID" ]] && return 0
  [[ -r /etc/os-release ]] || return 1
  # В os-release свой VERSION — читаем его только в подоболочке
  # shellcheck source=/dev/null
  IFS='|' read -r OS_ID OS_VER OS_CODENAME < <(. /etc/os-release \
    && printf '%s|%s|%s\n' "${ID:-}" "${VERSION_ID:-}" "${VERSION_CODENAME:-}")
  OS_LABEL="${OS_ID^} ${OS_VER:-${OS_CODENAME:-?}}"
  [[ -n "$OS_CODENAME" && -n "$OS_VER" ]] && OS_LABEL+=" ($OS_CODENAME)"
  return 0
}

# 0 — поддерживается; 1 — нет (причина в stdout).
checkOS() {
    #detect_os
    # shellcheck disable=SC1091
    [[ -r /etc/os-release ]] && source "/etc/os-release"; OS_ID="$ID"; OS_VER="$VERSION_ID" || { echo "Нет /etc/os-release!"; return 1; }
    version_ge() {
        local a="$1" b="$2"
        [[ "$a" == "$b" ]] && return 0
        local -a pa pb; IFS='.' read -ra pa <<<"$a"; IFS='.' read -ra pb <<<"$b"
        local i
        for ((i = 0; i < ${#pb[@]}; i++)); do
            local x="${pa[i]:-0}" y="${pb[i]:-0}"
            ((10#${x:-0} > 10#${y:-0})) && return 0
            ((10#${x:-0} < 10#${y:-0})) && return 1
        done
        return 0
    }
    case "$OS_ID" in
        "ubuntu") version_ge "$OS_VER" "24"    && os_type="deb"  || warn "Ubuntu ${OS_VER}: проверялось на 24.04+!" ;;
        "debian") version_ge "$OS_VER" "12"    && os_type="deb"  || warn "Debian ${OS_VER}: проверялось на 12+!" ;;
        "almalinux") version_ge "$OS_VER" "9"  && os_type="rhel" || warn "Almalinux ${OS_VER}: проверялось на 9+!" ;;
        "rocky") version_ge "$OS_VER" "9"      && os_type="rhel" || warn "Rocky ${OS_VER}: проверялось на 9+!" ;;
        "centos") version_ge "$OS_VER" "9"     && os_type="rhel" || warn "CentOS ${OS_VER}: проверялось на 9+!" ;;
        *) die "ОС '${OS_VER}' не проверялась; ожидается Ubuntu 24.04+ / Debian 12+ / Almalinux 9+ / Rocky 9+ / Centos 9+." ;;
    esac
    log "ОС: ${OS_ID} ${OS_VER}, Тип ОС: ${os_type}"
    if [[ "$os_type" == "rhel" ]]; then
        SRC_DIR="/usr/src"
        BASE_PKGS="amneziawg-dkms gcc make git tar gzip which curl pkg-config python3 python3-venv python3-pip golang-go"
        #setup_tmp="${SELF_DIR}/${mod_repo}-${mod_tmp_ver}"
    else
        SRC_DIR="${SRC_DIR:-/usr/local/src}"
        BASE_PKGS="dkms make curl ca-certificates iproute2 iptables python3 python3-venv python3-pip golang-go"
    fi
}

initialCheck() { isRoot; checkVirt; checkOS; }

#-> Агенту: ниже моя функция, которая проверяет, установлены ли пакеты. Используй её!
# И да надо представить, что система чистая, мне в прошлый раз, даже после установки
# уже много чего, тупо не хватило tar для установки DKMS. kernel-headers и пр. специфичные
# пакеты, dkms подтянет сам. kmod не знаю. 
#
#-> Функция проверки и установки пакетов от vados-dev в стиле dnf:
install_dnf_pkgs() {
    local packages=("$@")
    local to_install=()
    local deps_pkg
    log "Список: ${packages[*]}"
    for deps_pkg in "${packages[@]}"; do
        if ! dnf list installed "$deps_pkg" 2>/dev/null | grep -q "Installed Packages"; then
             to_install+=("$deps_pkg")
        fi
    done
        if [ ${#to_install[@]} -eq 0 ]; then
            ok_box "Все пакеты установлены."
            return 0
        else
            log "Установка: ${to_install[*]}..."
            dnf install -y ${to_install[*]} > /dev/null 2>&1 && ok_box "Пакеты установлены." || return 1
        fi
}

install_deps_rhel() {
  dnf -y install dnf-plugins-core
  # EPEL есть не на всех членах семейства (на Fedora не нужен).
  rpm -q epel-release >/dev/null 2>&1 || dnf -y install epel-release || true
  dnf config-manager --set-enabled crb >/dev/null 2>&1 || true

  # Ядро: либо указанное -k, либо текущее (как уже стоит — devel гарантируем).
  log "Проверка и установка зависимостей."
  if [ "$KERNEL" != "$(uname -r)" ]; then
    dnf -y install "kernel-$KERNEL" "kernel-core-$KERNEL" "kernel-devel-$KERNEL" \
                   "kernel-devel-matched-$KERNEL" "kernel-headers-$KERNEL"
  else
    dnf -y install kernel-devel kernel-devel-matched kernel-headers
  fi
  dnf -y install gcc make git tar gzip which curl libmnl-devel pkgconf dkms
}

install_deps_debian() {
  apt-get update -qq
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    build-essential dkms libmnl-dev pkg-config curl tar gzip
  if [ "$KERNEL" != "$(uname -r)" ] || ! dpkg -s "linux-headers-$KERNEL" >/dev/null 2>&1; then
    apt-get install -y "linux-headers-$KERNEL" \
      || die "Заголовки ядра $KERNEL не найдены в репозиториях — установите вручную"
  fi
}

enable_copr() {
  # Копр tigro — источник готовых пакетов amneziawg для RHEL-семейства.
  local os_ver arch
  os_ver="$(rpm -E '%{rhel}' 2>/dev/null || true)"
  case "$os_ver" in ''|*[!0-9]*) os_ver=10 ;; esac
  arch="$(uname -m)"
  dnf copr enable -y tigro/amneziawg "centos-stream-${os_ver}-${arch}"
}

#-> Агенту: ниже функция из скрипта с kmod, надо понять, нужна она вообще, или нет, всё и без неё работало.
# В RHEL / AlmaLinux / Rocky файл репозитория "dnf copr enable tigro/amneziawg" создается с
# неправильным базовым URL-адресом, который указывает на путь сборки EPEL (".../tigro/amneziawg/epel-$releasever-$basearch/").
# Пакеты для этих систем на самом деле находятся в папке "rhel", поэтому только сегмент "epel"
# переименовывается в "rhel" (версия выпуска и $basearch остаются без изменений). CentOS Stream самостоятельно обращается к
# правильному репозиторию и намеренно оставлен без изменений.
fixCoprRepoForRhel() {
	local repo_file
	repo_file=$(grep -rlE '^baseurl=.*tigro/amneziawg/epel' /etc/yum.repos.d/ 2>/dev/null | grep '\.repo$')
	[[ -z ${repo_file} ]] && return 0
	sed -i 's#amneziawg/epel#amneziawg/rhel#g' ${repo_file}
	log "Исправлен базовый URL copr для tigro/amneziawg (epel -> rhel) в: ${repo_file}"
}

install_prebuilt_rhel() {
  enable_copr
  dnf clean all >/dev/null 2>&1 || true
  dnf makecache >/dev/null 2>&1 || true
  dnf -y install amneziawg-dkms
}

install_prebuilt_debian() {
  if ! apt-get install -y amneziawg-dkms 2>/dev/null; then
    die "Пакет amneziawg-dkms не найден. Добавьте репозиторий AmneziaWG по их инструкции и перезапустите скрипт."
  fi
}

build_local() {
  local src_dir ver
  src_dir="${REPO_ROOT}/src"
  [ -f "$src_dir/Makefile" ] || die "Сборка требует локального дерева: не найден $src_dir/Makefile"

  ver="$(make -s -C "$src_dir" print-version 2>/dev/null | tail -n1)"
  [ -n "$ver" ] || die "WIREGUARD_VERSION не определён в src/version.h"
  log "Сборка из дерева ${REPO_ROOT}: версия $ver, ядро $KERNEL"

  # dkms-install копирует исходники в /usr/src/amneziawg-<ver> и прописывает версию.
  make -C "$src_dir" dkms-install DESTDIR=/ "DKMSDIR=/usr/src/${MODULE_NAME}-${ver}" \
       "WIREGUARD_VERSION=$ver" >/dev/null

  dkms remove -m "$MODULE_NAME" -v "$ver" --all >/dev/null 2>&1 || true
  cmd dkms add    -m "$MODULE_NAME" -v "$ver"
  cmd dkms build  -m "$MODULE_NAME" -v "$ver" -k "$KERNEL"
  cmd dkms install -m "$MODULE_NAME" -v "$ver" -k "$KERNEL"
  depmod -a "$KERNEL"

  local ko mver
  ko="$(find "/lib/modules/$KERNEL" -name 'amneziawg.ko*' | head -n1)"
  [ -n "$ko" ] || die "Модуль не найден в /lib/modules/$KERNEL после установки"
  mver="$(modinfo -F version "$ko" 2>/dev/null || true)"
  case "$mver" in
    *-vds) ;;
    *) die "Установлен не форковый модуль (version=$mver) — проверьте, нет ли копровского amneziawg-dkms" ;;
  esac
  log "Установлен модуль: $ko (version=$mver, vermagic=$(modinfo -F vermagic "$ko"))"
}

#-> Агенту:
# Ниже функция, которая в том числе устанавливает и kmod для rhel систем.
# Надо проверить нужно ли нам это про ubuntu/debian, если нет, то выкинуть.
# Далее проверяем какое ядро и что за kmod предлагается, если не сходится,
# сообщаем об этом и спрашиваем, ставиль ли DKMS (если применимо к OS).
# Причём я не проверял, могу только на Альме 10 проверить, сможет ди она поставить
# amneziawg-dkms. Для Centos 10 Stream, точно установка из моей репо по схеме,
# которая здесь использовалась ранее.
#
install_kmod() {
	# Установить инструменты и модуль AmneziaWG
	if [[ ${OS} == 'ubuntu' ]]; then
		if [[ -e /etc/apt/sources.list.d/ubuntu.sources ]]; then
			if ! grep -q "deb-src" /etc/apt/sources.list.d/ubuntu.sources; then
				cp /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list.d/amneziawg.sources
				sed -i 's/deb/deb-src/' /etc/apt/sources.list.d/amneziawg.sources
			fi
		else
			if ! grep -q "^deb-src" /etc/apt/sources.list; then
				cp /etc/apt/sources.list /etc/apt/sources.list.d/amneziawg.sources.list
				sed -i 's/^deb/deb-src/' /etc/apt/sources.list.d/amneziawg.sources.list
			fi
		fi
		apt install -y software-properties-common
		add-apt-repository -y ppa:amnezia/ppa
		apt install -y amneziawg amneziawg-tools qrencode
	elif [[ ${OS} == 'debian' ]]; then
		if ! grep -q "^deb-src" /etc/apt/sources.list; then
			cp /etc/apt/sources.list /etc/apt/sources.list.d/amneziawg.sources.list
			sed -i 's/^deb/deb-src/' /etc/apt/sources.list.d/amneziawg.sources.list
		fi
		apt-key adv --keyserver keyserver.ubuntu.com --recv-keys 57290828
		echo "deb https://ppa.launchpadcontent.net/amnezia/ppa/ubuntu focal main" >>/etc/apt/sources.list.d/amneziawg.sources.list
		echo "deb-src https://ppa.launchpadcontent.net/amnezia/ppa/ubuntu focal main" >>/etc/apt/sources.list.d/amneziawg.sources.list
		apt update
		apt install -y amneziawg amneziawg-tools qrencode iptables
	elif [[ ${OS} == 'fedora' ]]; then
		dnf config-manager --set-enabled crb
		dnf install -y epel-release
		dnf copr enable -y tigro/amneziawg
		dnf install -y amneziawg-kmod amneziawg-tools qrencode iptables
	elif [[ ${OS} == 'centos' ]] || [[ ${OS} == 'rhel' ]] || [[ ${OS} == 'almalinux' ]] || [[ ${OS} == 'rocky' ]]; then
		dnf config-manager --set-enabled crb
		dnf install -y epel-release
		dnf copr enable -y tigro/amneziawg
		# RHEL/AlmaLinux/Rocky получают неверный базовый URL-адрес "epel" от copr — замените его на "rhel".
		# CentOS Stream уже указывает на правильный репозиторий, поэтому его мы не трогаем.
		if [[ ${OS} != 'centos' ]]; then
			fixCoprRepoForRhel
		fi
		#-> Агенту: 
		# Было: dnf install -y kmod-amneziawg amneziawg-tools qrencode #iptables
		# iptables точно не ставим и не юзаем нигде!
		# Перечислить в переменной сверху и подставить сюда.
		install_dnf_pkgs "${dnf_kmod_pkgs[@]}" > /dev/null 2>&1 || return 1
	fi
}

remove_dkms_module() {
    # Удаляем все установленные версии модуля из DKMS.
    local found=0
    if rpm -q amneziawg-dkms >/dev/null 2>&1; then
      warn "Модуль установлен пакетом amneziawg-dkms — корректнее удалить его через 'dnf remove amneziawg-dkms'."
    fi
    while read -r ver _; do
        [ -n "$ver" ] || continue
        found=1
        cmd dkms remove -m "$MODULE_NAME" -v "$ver" --all
    done < <(dkms status 2>/dev/null | awk -F'[ /,:]' -v m="$MODULE_NAME" '$1==m {print $2}')
    [ "$found" = "1" ] || log "Модуль в DKMS не найден — удалять нечего."
}

add_awg_to_modules() {
    mkdir -p "$(dirname "$amf")" || return 1
    if ! grep -qxF 'amneziawg' "$amf" 2>/dev/null; then
        echo "amneziawg" > "$amf" || { warn "Write error $amf"; return 1; }
        log "Добавлено в $amf."
    fi
}

del_awg_from_modules() {
    rm -f "$amf" || { warn "Remove error $amf"; return 1; }
    log "$amf удалён."
}

load_module() {
    local out
    log "Выполняю: modprobe amneziawg"
    if ! out="$(modprobe amneziawg 2>&1)"; then
        err "Модуль не загрузился: $out"
        return 1
    fi
    return 0
}

check_module() {
    if ! lsmod | grep -q -w amneziawg; then
        log "Модуль не загружен, загружаю."
        load_module || return 1
        log "Модуль загружен."
        add_awg_to_modules || return 1
    else
        log "Модуль amneziawg загружен."
    fi

    log "Информация о модуле:"
    modinfo amneziawg | grep -E "filename|version|vermagic|srcversion" || true
}

main() {
  # Check for root, virt, OS...
  initialCheck

  if [ "$REMOVE" = "1" ]; then
    if [ "$AUTO" != "1" ]; then
      confirm "Удалить модуль $MODULE_NAME (DKMS) и запись автозагрузки $amf?"
    fi
    # Выгрузить, если загружен (интерфейсы awg* — на совести админа).
    if grep -q '^amneziawg' /proc/modules 2>/dev/null; then
      if out="$(ls /sys/module/amneziawg/holders 2>/dev/null)" && [ -n "$out" ]; then
        die "Модуль используется: держатели — $out. Удалите интерфейсы awg* и повторите."
      fi
      cmd modprobe -r amneziawg || warn "modprobe -r amneziawg не сработал — модуль, возможно, в использовании"
    fi
    remove_dkms_module
    del_awg_from_modules
    depmod -a "$KERNEL"
    log "Удаление завершено."
    exit 0
  fi
  if [ "$DEPS_ONLY" = "1" ]; then
    install_deps
    log "Готово: зависимости установлены (режим -d)."
    exit 0
  fi

  if [ "$AUTO" != "1" ]; then
    confirm "Установить зависимости и модуль $MODULE_NAME для ядра $KERNEL?"
  fi

  install_deps

  if { [ "$LOCAL_BUILD" = "1" ] || [ "$STANDALONE" = "1" ]; } && [ "$FORCE_PREBUILT" != "1" ]; then
    build_local
  else
    if [ "$STANDALONE" = "1" ]; then
      warn "--prebuilt в standalone ставит апстримный пакет amneziawg-dkms из copr — БЕЗ правок VDS."
    fi
    case "$PKG" in
      dnf) install_prebuilt_rhel ;;
      apt) install_prebuilt_debian ;;
    esac
    log "Установлен готовый пакет amneziawg-dkms."
  fi

  if [ "$QUIET" = "1" ]; then
    log "Готово (режим -s: сеть и сервисы не тронуты)."
    exit 0
  fi

  # Полная установка на боевой машине: пересоздание интерфейсов оставляем админу,
  # модуль перечитываем через check_module; если уже был загружен — это может
  # быть старая версия, админу виднее, перезапускать ли интерфейсы.
  if grep -q '^amneziawg' /proc/modules 2>/dev/null; then
    warn "Модуль уже загружен — возможно, это старая версия. Для перезагрузки: удалите интерфейсы awg*, затем modprobe -r amneziawg и modprobe amneziawg."
  fi
  check_module || die "Проверка/загрузка модуля не прошли"
  log "Готово."
}

install_deps() {
  case "$PKG" in
    dnf) install_deps_rhel ;;
    apt) install_deps_debian ;;
  esac
}

main "$@"
