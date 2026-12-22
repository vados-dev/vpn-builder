### New
Тогда на MikroTik не нужно ни списков, ни таблиц, ни mangle — вообще ничего. Роутер перестаёт решать, кто RU, а кто нет: пусть решает CentOS, а MikroTik остаётся тупым NAT-роутером. И кстати, зря ты его вообще загружал списком — в памяти такие списки не живут, они в RAM, но.import 8700 записей на слабом CPU реально подвешивает машину. Не важно: в схеме ниже MikroTik списка не увидит вовсе.

Идея
Клиенты отправляют всё не на MikroTik, а сразу на CentOS — это делается одной строчкой в DHCP (gateway=10.30.30.33). CentOS делит: RU — обратно на MikroTik (10.30.30.1) и дальше в провайдера, всё остальное — в awg0. У MikroTik основной дефолт остаётся на провайдера, поэтому возвратный RU-трафик от 33 он просто пересылает наружу — зацикливание невозможно в принципе, ему нечего «возвращать» на 33.

На MikroTik — три строки
```rsc
/ip dhcp-server network set [find address=10.30.30.0/24] gateway=10.30.30.33
```

Больше ничего. Дефолт в main не трогаем, masquerade на WAN уже покрывает этот случай (источник у пакетов — клиентские 10.30.30.x). Для подстраховки, если CentOS умрёт:

```rsc
/tool netwatch add host=10.30.30.33 interval=30s \
  down-script="/ip dhcp-server network set [find address=10.30.30.0/24] gateway=10.30.30.1" \
  up-script="/ip dhcp-server network set [find address=10.30.30.0/24] gateway=10.30.30.33"
```

Клиенты подхватят новый шлюз при следующем renew — или по переподключению Wi-Fi.

На CentOS — поправка к вчерашнему скрипту
Шлюз наружу для RU-сегмента теперь — сам MikroTik, и локальную подсеть надо выпускать мимо таблицы 100. Вместо перечисления приватных сетей — красивый трюк suppress_prefixlength:

```bash
#!/usr/bin/env bash
set -euo pipefail

LAN_IF="br0"        # интерфейс CentOS в LAN — сверь: ip -br a
AWG_IF="awg0"
TBL=100
GWMIK="10.30.30.1"  # MikroTik

CACHE=/var/lib/ru-split
mkdir -p "$CACHE"

# --- RU-список: сеть или кеш (скачивание как раньше) ---
if curl -fsSL --max-time 30 \
     "https://www.ipdeny.com/ipblocks/data/aggregated/ru-aggregated.zone" \
     -o "$CACHE/ru4.zone"; then
  :
elif [ ! -s "$CACHE/ru4.zone" ]; then
  echo "нет ни сети, ни кеша" >&2; exit 1
fi
curl -fsSL --max-time 30 \
  "https://www.ipdeny.com/ipblocks/data/aggregated/ru6-aggregated.zone" \
  -o "$CACHE/ru6.zone" || true

# --- правила: сначала «локальное смотрит main», затем всё LAN - в таблицу 100 ---
ip rule del priority 10000 2>/dev/null || true
ip rule del priority 9000 2>/dev/null || true
ip rule add iif "$LAN_IF" lookup main suppress_prefixlength 0 priority 9000
ip rule add iif "$LAN_IF" lookup "$TBL" priority 10000

# --- таблица 100: default в туннель, RU и приватные - обратно на MikroTik ---
ip route flush table "$TBL"
ip route add default dev "$AWG_IF" table "$TBL"
for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
  ip route add "$net" via "$GWMIK" dev "$LAN_IF" table "$TBL"
done

tr -d '\r' < "$CACHE/ru4.zone" | sed '/^$/d' | \
  awk -v gw="$GWMIK" -v dev="$LAN_IF" -v tbl="$TBL" \
    '{ print "route add", $1, "via", gw, "dev", dev, "table", tbl }' \
  > "$CACHE/ru4.batch"
ip -force -batch "$CACHE/ru4.batch"

if [ -s "$CACHE/ru6.zone" ]; then
  tr -d '\r' < "$CACHE/ru6.zone" | sed '/^$/d' | \
    awk -v gw="$GWMIK" -v dev="$LAN_IF" -v tbl="$TBL" \
      '{ print "route add", $1, "via", gw, "dev", dev, "table", tbl }' \
    > "$CACHE/ru6.batch"
  ip -6 -force -batch "$CACHE/ru6.batch"
fi

ip route flush cache
```

Что тут происходит: правило с приоритетом 9000 отправляет в main всё, для чего в main есть хоть какой-то конкретный маршрут (connected-подсети, туннельная подсеть awg) — то есть клиент→сервер, клиент→MikroTik и обратные пакеты туннеля идут напрямую по L2. Всё прочее из LAN проваливается в таблицу 100: RU — на 10.30.30.1, остальное — в awg0. Дефолт самой CentOS в main оставь через MikroTik — тогда и DNS-сервер, и сам сервер всегда ходят напрямую, как и раньше.

systemd-юниты и таймер из вчерашнего ответа остаются без изменений, только After= для awg-сервиса.

Проверки
```bash
ip rule show
ip route get 77.88.8.8 iif br0   # via 10.30.30.1
ip route get 1.1.1.1 iif br0     # dev awg0
ip route get 10.30.30.20 iif br0 # dev br0, локально
```

И на клиенте после renew: RU-сайт видит питерский IP, зарубежный — VPS. awg-quick down — RU живёт, зарубежное проваливается в прямой маршрут.

Три подводных камня
IPv6. Если MikroTik раздаёт IPv6 по RA, клиенты с валидным v6-адресом пойдут в мир мимо CentOS — сплит обойдён. Если RA отключён или IPv6 в LAN нет — проблемы нет.
Статические шлюзы. Устройства с руками прописанным gateway 10.30.30.1 продолжат ходить мимо туннеля. Проверь компы с ручной настройкой.
Пока CentOS перезагружается — клиенты без интернета до срабатывания netwatch и renew. Это цена «роутер ничего не решает»; если некомфортно, вернёмся к нему позже — например, резервным DHCP-вариантом.
Да, и вспоминая переписку: тут нечему «ложиться» — MikroTik теперь вообще не хранит ничего сверх одного сетевого адреса в DHCP. Внешний IP для RU-ресурсов по-прежнему питерский, для остального — VPS.


### Old

Без пакетных фильтров вообще — ни iptables, ни nftables, ни ebtables. Это и не обязательно: у Linux split-routing делается чистым iproute2 — ip rule + ip route, ни одного пакетного фильтра в системе. Сети RU просто вносятся в таблицу маршрутизации, маркировка не нужна.

Поправлю сам себя из прошлого ответа: агрегированный список ipdeny для RU — это не «сотни строк», а несколько тысяч CIDR. Для Linux-ядра это копейки (таблица маршрутизации спокойно держит десятки тысяч маршрутов, памяти — порядка мегабайта), в отличие от флеша MikroTik. Так что на CentOS полный список уместен целиком.

Как это устроено
Пришёл трафик с MikroTik на br0 → смотрится таблица 100: RU-сети идут через обычный аплинк (то есть обратно через MikroTik и наружу), всё остальное — в awg0.
Трафик самого сервера таблицу 100 не трогает — правило срабатывает только на вход с br0, так что unbound, fail2ban и apt живут в своей основной таблице и не зависят от туннеля.
NAT нигде на CentOS не нужен: на зарубежной стороне NAT делает VPS (masquerade у него), на RU-стороне — MikroTik, как и сейчас. Единственное требование — в конфиге пира на VPS AllowedIPs должен включать твою LAN-сеть (например 10.30.30.0/24), иначе ответы в туннель не вернутся.
Подстраховка встроена в саму схему: если туннель лежит, маршрут default dev awg0 исчезает из таблицы вместе с интерфейсом — поиск проваливается в основную таблицу, и зарубежный трафик тоже уходит напрямую. RU при этом всегда прямые.
Скрипт
/usr/local/sbin/ru-split.sh:

```bash
#!/usr/bin/env bash
set -euo pipefail

LAN_IF="br0"     # интерфейс, на который приходит трафик от MikroTik — сверь: ip -br a
AWG_IF="awg0"    # туннельный интерфейс
TBL=100

CACHE=/var/lib/ru-split
mkdir -p "$CACHE"

# --- какой шлюз/dev у основного аплинка: туда же пойдёт RU-трафик ---
DEF=$(ip route show default | head -1)
case "$DEF" in
  *"dev ${AWG_IF}"*) echo "основной default смотрит в туннель — проверь топологию" >&2; exit 1 ;;
esac
GW=$(awk '{for(i=1;i<NF;i++) if($i=="via") print $(i+1); exit}' <<<"$DEF")
DEV=$(awk '{for(i=1;i<NF;i++) if($i=="dev") print $(i+1); exit}' <<<"$DEF")

# --- список RU-сетей: сеть, при неудаче кеш ---
if curl -fsSL --max-time 30 \
     "https://www.ipdeny.com/ipblocks/data/aggregated/ru-aggregated.zone" \
     -o "$CACHE/ru4.zone"; then
  :
elif [ ! -s "$CACHE/ru4.zone" ]; then
  echo "нет ни сети, ни кеша" >&2; exit 1
fi
curl -fsSL --max-time 30 \
  "https://www.ipdeny.com/ipblocks/data/aggregated/ru6-aggregated.zone" \
  -o "$CACHE/ru6.zone" || true

# --- таблица 100: default в туннель, приватные диапазоны - напрямую ---
ip route flush table "$TBL"
ip route add default dev "$AWG_IF" table "$TBL"
for net in 10.0.0.0/8 172.16.0.0/12 192.168.0.0/16; do
  if [ -n "$GW" ]; then
    ip route add "$net" via "$GW" dev "$DEV" table "$TBL"
  else
    ip route add "$net" dev "$DEV" table "$TBL"
  fi
done

# --- RU IPv4 и IPv6 пачкой через ip -batch ---
tr -d '\r' < "$CACHE/ru4.zone" | sed '/^$/d' | \
  awk -v gw="$GW" -v dev="$DEV" -v tbl="$TBL" \
    '{ if (gw) print "route add", $1, "via", gw, "dev", dev, "table", tbl;
       else   print "route add", $1, "dev", dev, "table", tbl }' \
  > "$CACHE/ru4.batch"
ip -force -batch "$CACHE/ru4.batch"

if [ -s "$CACHE/ru6.zone" ]; then
  tr -d '\r' < "$CACHE/ru6.zone" | sed '/^$/d' | \
    awk -v dev="$DEV" -v tbl="$TBL" \
      '{ print "route add", $1, "dev", dev, "table", tbl }' \
    > "$CACHE/ru6.batch"
  ip -6 -force -batch "$CACHE/ru6.batch"
fi

# --- одно-единственное правило: всё, что вошло с LAN, смотрит таблицу 100 ---
ip rule add iif "$LAN_IF" lookup "$TBL" priority 10000 2>/dev/null || true
ip route flush cache
```

```bash
chmod +x /usr/local/sbin/ru-split.sh
```
Предыдущие артефакты раздаём, раз пошли без фильтров:

```bash
rm -f /etc/nftables/rusplit.nft /var/lib/ru-split/ru-nft-sets.nft
```
Автозапуск и обновление
/etc/systemd/system/ru-split.service:

```ini
[Unit]
Description=RU split routing (policy routing, no packet filters)
After=network-online.target awg-quick@awg0.service
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/ru-split.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
```

`/etc/systemd/system/ru-split.timer — без изменений: OnCalendar=Sun 04:00, Persistent=true.`

```ini
[Unit]
Description=Weekly RU netlist update

[Timer]
OnCalendar=Sun 04:00
Persistent=true

[Install]
WantedBy=timers.target
```

```bash
systemctl daemon-reload
systemctl enable --now ru-split.service ru-split.timer
```

И форвардинг, если ещё не включён (это sysctl, не фильтр):

```bash
sysctl -w net.ipv4.ip_forward=1
echo 'net.ipv4.ip_forward = 1' > /etc/sysctl.d/90-forward.conf
```
Проверки
```bash
ip rule show                       # 10000: from all iif br0 lookup 100
ip route show table 100 | head -5  # default dev awg0 + RU-сети
ip route show table 100 | wc -l    # несколько тысяч — норма
ip route get 77.88.8.8 iif br0     # должен показать путь через аплинк
ip route get 1.1.1.1 iif br0       # должен показать awg0
```
С клиента: RU-ресурс видит питерский IP, зарубежный — адрес VPS. Гасишь awg-quick down — RU живы, остальное проваливается в прямой маршрут.

Что проверить у соседей по схеме
MikroTik: раз он уже заворачивает LAN на сервер, удостоверься, что его masquerade на WAN не избегает трафика, который уходит и возвращается через CentOS, — по классике правило srcnat out-interface=WAN покрывает и этот случай, но глянь ip firewall nat print.
VPS: AllowedIPs пира должен включать LAN-подсеть, иначе туннельная половина будет молча молчать — симптом уже знакомый.
Из интересного здесь ровно один инструмент — ip route get ... iif br0: он показывает решение маршрутизатора вживую, как будто пакет уже пришёл с LAN. Если оба get показывают ожидаемое — схема собрана, фильтры не понадобились вовсе.
