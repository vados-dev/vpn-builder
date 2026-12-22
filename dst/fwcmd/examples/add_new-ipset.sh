#!/usr/bin/env bash

fwperm --new-ipset=wl_v4 --type=hash:net --option=maxelem=65536
fwperm --new-ipset=wl_v6 --type=hash:net --option=family=inet6 --option=maxelem=65536
fwperm --new-ipset=ru_v4 --type=hash:net --option=maxelem=131072
fwperm --new-ipset=ru_v6 --type=hash:net --option=family=inet6 --option=maxelem=131072
