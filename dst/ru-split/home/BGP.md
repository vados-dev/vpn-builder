
# CentOS: FRR как BGP-оракул

```bash
dnf install -y frr
```

Скрипт скачивает список (кеш и таймер из прошлого ответа остаются), генерирует конфиг bgpd с network-строками и перечитывает его:

```bash
# добавить в конец /usr/local/sbin/ru-split.sh

BGP_CONF=/etc/frr/bgpd.conf
{
  echo "frr version 10"
  echo "frr defaults traditional"
  echo "hostname ru-split"
  echo "log syslog"
  echo "router bgp 65010"
  echo " bgp router-id 10.30.30.33"
  echo " no bgp ebgp-requires-policy"
  echo " neighbor 10.30.30.1 remote-as 65001"
  echo " address-family ipv4 unicast"
  echo "  neighbor 10.30.30.1 activate"
  tr -d '\r' < "$CACHE/ru4.zone" | sed '/^$/d; s/^/  network /'
  echo " exit-address-family"
  if [ -s "$CACHE/ru6.zone" ]; then
    echo " address-family ipv6 unicast"
    echo "  neighbor 10.30.30.1 activate"
    tr -d '\r' < "$CACHE/ru6.zone" | sed '/^$/d; s/^/  network /'
    echo " exit-address-family"
  fi
} > "$BGP_CONF"
systemctl reload frr
```

```bash
systemctl enable --now frr
```

Ядро всё равно получит RU-маршруты в таблицу 100 из прошлой версии скрипта — они останутся fallback'ом: если BGP-сессия ляжет, а Микрот отправит RU-трафик на 33, сервер знаешь, куда его вернуть.

MikroTik: принять маршруты
```rsc
/routing filter rule add chain=ru-in rule="if (dst == 0.0.0.0/0) {reject}"

/routing bgp connection add \
    name=ru-from-33 \
    local.address=10.30.30.1 local.as=65001 \
    remote.address=10.30.30.33 remote.as=65010 \
    input.filter=ru-in
```

Фильтр — защита от случайного дефолта с сервера: он не должен перебить маршрут к провайдеру, иначе вместо сплита получишь «всё через 33» вторым способом. Если твой «всё через 33» сделан через mangle и отдельную таблицу маршрутизации — добавь в connection routing-table=<имя таблицы>, иначе маршруты лягут в main и сплита не случится.

Грабли
Static default на 33 — проверь check-gateway. Если у тебя на Микроте дефолт gateway=10.30.30.33 без проверки, то при выключенном сервере маршрут останется висеть и интернета не будет ни у кого. Добавь:
```rsc
/ip route set [find gateway=10.30.30.33] check-gateway=arp
```

arp, а не ping — чтобы не зависеть от того, отвечает ли сервер на ICMP. Тогда смерть 33 = маршрут исчез = всё (включая RU) уходит напрямую. Полная подстраховка без единого скрипта.

eBGP между соседями в одной подсети — это норма, TTL=1, multihop не нужен.
IPv6: если раздаёшь — обзаведись и v6-семейством, иначе v6-клиенты пойдут мимо сплита.
Список обновляется по-прежнему еженедельным таймером на CentOS; Микрот узнаёт об изменениях сам, через BGP-обновления, ничего не трогая.
Проверка: на Микроте /routing route print where bgp — должны появиться тысячи записей с протоколом b; /system resource print до и после — убедись, что RAM не просела заметно. С клиента — трейс до Госуслуг (напрямую, первый хоп — провайдер) и до любого зарубежника (первый хоп — 33).

Так что да: BGP — самый чистый вариант для твоей связки, Микроту от него только польза. Но если захочешь минимальный вариант — он и без BGP работает, просто RU будет ходить с лишним хопом через 33.