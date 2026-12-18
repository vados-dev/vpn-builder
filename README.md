# vpn-builder

<div align="center">

[![License: MIT](https://img.shields.io/badge/License-MIT-brightgreen?style=flat-square&labelColor=grey)](https://opensource.org/licenses/MIT)
[![Platform](https://img.shields.io/badge/CentOS%209%2B-8A2BE2?style=flat-square&logo=centos&logoColor=white&labelColor=black)](https://www.centos.org/)
[![Platform](https://img.shields.io/badge/Ubuntu%2024%20%2F%20Debian%2012%2B-E95420?style=flat-square&logo=ubuntu&logoColor=white&labelColor=black)](https://ubuntu.com/)
[![AmneziaWG](https://img.shields.io/badge/AmneziaWG%203.1-red?style=flat-square&logo=wireguard&logoColor=red&labelColor=black)](#)
[![Release](https://img.shields.io/github/v/release/vados-dev/amneziawg-linux-kernel-module-vds?style=flat-square&logo=github)](https://github.com/vados-dev/amneziawg-linux-kernel-module-vds/releases)


** Разработка установщика для быстрого развёртывания VPN серверов **

[Описание](#описание) • [Features](#-features) • [Installation](#-installation) • [Screenshots](#-screenshots) • [Troubleshooting](#-troubleshooting)

</div>

---

## Переименование сетевого интерфейса в CentOS Stream 10: `ens3` → `eth0`

> Актуально для Stream 9/10 и RHEL 9/10. Классические рецепты с `70-persistent-net.rules` из сети — безнадёжно устарели: схема в systemd поменялась.

### Как теперь работает именование

- Файлов `80-net-name-slot.rules` больше нет. Вместо него — связка
  `80-net-setup-link.rules` + `/usr/lib/systemd/network/99-default.link`
  с политикой `NamePolicy=keep kernel database onboard slot path`.
- `80-net-setup-link.rules` переименовывает интерфейс **только если имя ещё
  пустое** — ключевая строка:
  `NAME=="", ENV{ID_NET_NAME}!="", NAME="$env{ID_NET_NAME}"`.
- udev применяет все совпавшие правила **подряд**, побеждает **последнее**
  присвоение `NAME=` (last match wins), а не «кто выше по номеру».

### Почему правило с `KERNEL=="ens3"` не срабатывает

В момент отработки add-события интерфейс ещё называется ядерным именем
(на virtio это `eth0`). Имя `ens3` появляется **после** 80-го правила.
Условие `KERNEL=="ens3"` в своём правиле никогда не совпадёт.

### Рабочее правило (вариант 1 — рекомендованный)

Файл: `/etc/udev/rules.d/70-persistent-net.rules` (номер строго **меньше 80**):

```
SUBSYSTEM=="net", ACTION=="add", ATTR{address}=="02:00:00:13:d1:0b", ATTR{type}=="1", NAME="eth0"
```

- MAC — свой, смотри в `ip link show`.
- Условие `KERNEL=` — убрать.
- Свой файл идёт до 80-го → ставит `eth0` → в 80-м `NAME==""` уже не
  совпадает → имя остаётся `eth0`. Ничего не маскируем, переживёт
  обновления systemd.

### Вариант 2 — официальный путь systemd (.link-файл)

`/etc/systemd/network/10-eth0.link` (имя файла обязательно **меньше**
`99-default.link`, иначе дефолтный перехватит):

```ini
[Match]
MACAddress=02:00:00:13:d1:0b

[Link]
Name=eth0
```

### Вариант 3 — глобальный откат именования (grub)

В `GRUB_CMDLINE_LINUX` добавить `net.ifnames=0 biosdevname=0`, затем:

```bash
grub2-mkconfig -o /boot/grub2/grub.cfg
```

Действует на **все** интерфейсы сразу.

### Применение и проверка

```bash
udevadm control --reload-rules

# чистовой путь — ребут. Быстрый, без ребута:
ip link set ens3 down
ip link set ens3 name eth0     # rename работает только при опущенном интерфейсе
ip link set ens3 up
```

После ручного rename ядро ставит `name_assign_type=4` (userspace) и
.link-файлы повторно такой интерфейс переименовывать откажутся.

### NetworkManager: не забыть

После переименования NM про новое имя ничего не знает — теряются настройки IP:

```bash
nmcli con show
nmcli con mod "имя-профиля" connection.interface-name eth0
```

Надёжнее — привязать профиль по MAC (в keyfile-профиле
`[ethernet] mac-address=...`): смена имени интерфейса тогда вообще не
ломает сеть.

### Диагностика, если не завелось

```bash
udevadm test $(udevadm info -q path /sys/class/net/ens3) 2>&1 | grep -E 'rules|NAME'
journalctl -b | grep -i rename
```

Первая команда показывает все срабатывающие правила в реальном порядке —
видно, какое правило последним ставит NAME.

### Ловушка с симлинком /dev/null

Симлинк на `/dev/null` маскирует правило только если такой файл
**существует** в оригинале. Маскировать несуществующий
(`80-net-name-slot.rules`) — мёртвый груз: файл в системе давно исчез.

---

## Сетевое тюнингирование: `awg-tune.sh`

Скрипт sysctl-тюнинга для AmneziaWG/WireGuard site-to-site: предпроверка →
аудит управляемых ключей → шаги с подтверждением → apply → чистка
legacy-конфигов → проверка фактических значений.

- Один источник правды: массивы `PAIRS_*` → `MANAGED_KEYS` (шаги, аудит,
  чистка).
- Один файл `/etc/sysctl.d/99-awg-tune.conf`; исключение — `kernel.printk`
  в `/etc/sysctl.conf` (читается последним, его не перекроет ни один drop-in).
- `LOCAL_WRITE=1` — сохранить одобренную очередь в текущую папку
  (для машин, недоступных при перезагрузке).
- Своп: раздел не трогаем; swap-файл создаётся только при полном отсутствии
  свопа. `swappiness`/`page-cluster` — всегда в очереди.


## 📋 Описание










## Установка и Запуск pm
Быстрая команда (установка в /usr/local/bin):
```bash
curl -fsSL -o /tmp/install-pm.sh https://raw.githubusercontent.com/vados-dev/vpn-builder/master/compat/install-pm.sh \
  && sudo bash /tmp/install-pm.sh -i \
  && rm -f /tmp/install-pm.sh
```
    Проверка: pm --help и pm list installed | head.

Вариант без root (в ~/bin):
```bash
mkdir -p ~/bin \
  && curl -fsSL -o /tmp/install-pm.sh https://raw.githubusercontent.com/vados-dev/vpn-builder/master/compat/install-pm.sh \
  && sudo bash /tmp/install-pm.sh -i ~/bin \
  && rm -f /tmp/install-pm.sh
```
    Проверка: pm --help и pm list installed | head.

Разовое использование без установки:
```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/vados-dev/vpn-builder/master/compat/install-pm.sh)" pm list installed
```
    Работает, потому что -i и usage() не задействуются, а $0 подменяется на pm.

    ```
input_cmd()   - Функция для отображения первичной обработки и запрошенной команды,
                захвата при необходимости ответов от других функций и передачи их
                куда-то ещё в зависимости о аргументов (возможно этим должна заниматься функция overlay_cmd).
                Первичная задача - отображение выполняемой команды и передача её в функцию overlay_cmd.
                (dbg - первичная зона ответственности этой команды)
overlay_cmd() - Функция для выполнения команды, захвата при не обходимости
                (dbg может иметь хоть 20 значений) и вывода результата.
                Она может быть достаточно ёмкой и/или даже подключаться из готовой,
                кроссплатформенной библиотеки... Предложи варианты!
                Важно чтобы она была универсальной, т.е. могла поймать и "да|нет" из confirm.
                И найти по ключевым словам в более серьёзном выводе.
ok()          - простая функция для вывода простого результата выполнения команды.
                например такой как confirm, всё что от неё требуется, вывести крестик/галочку "[Ok]/[X]".
                И минимум текста, который можно ей передать аргументами, либо значениями по умолчанию в самой функции.
                В любом случае, эта функция сама ничего не определяет, она только получае [0|1] или [true|false] на входе.
                Возможно она даже ничего не выводит, а отдаёт на вывод другой функции,
                которая использует именно конкретику и однозначность функции ok.

run_cmd()   { [ "$dbg" -eq 1 ] && cmd "$@"; color_cmd "$@"; }
    ```