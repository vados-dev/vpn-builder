#!/usr/bin/env bash

### Основные переменные:
########################
#-> Статические системные:
SYSCONF_DIR="/etc"
#-> Статические корневые:
VPN_DIR="${SYSCONF_DIR}/VPN"
VPN_CONFIGS="${VPN_DIR}/configs"
VPN_TOOLS="${VPN_DIR}/tools"
VPN_HELPERS="${VPN_DIR}/helpers"

PROJ_NAME="awg-multitools"
INCLUDE_DIR="${VPN_TOOLS}/${PROJ_NAME}/include"

#-> Вычисленные:
SELF="$(readlink -f "${BASH_SOURCE[0]}")"
PARENT_DIR="${SELF%/*}"
#SELF_DIR=${SELF%/*}
#me_ext=$(basename "$0")
#me="${me_ext%.*}"
#action="$(echo "$me" | cut -d'Post' -f1)"

#-> Инклюды:
env_inc="${INCLUDE_DIR}/.${PROJ_NAME}-env"
colors_inc="${INCLUDE_DIR}/.${PROJ_NAME}-colors"
output_inc="${INCLUDE_DIR}/.${PROJ_NAME}-output"
input_inc="${INCLUDE_DIR}/.${PROJ_NAME}-input"
functions_inc="${INCLUDE_DIR}/.${PROJ_NAME}-functions"
firewalld_inc="${INCLUDE_DIR}/.${firewalld-env}"

[[ "${dbg:-0}" == "1" ]] && set -x

#-> Подключаем инклюды:
#######################
#source $env_inc
#source $colors_inc
#source $output_inc
#source $input_inc
#source $functions_inc
#source $firewalld_inc

conname="awg-tun0"

#nmls
#nmcli connection modify awg-tun vpn.data "interface=awg-tun0"
#nmup ${conname}
#nmcli c up ${conname}
#nmcli connection delete ${conname} vpn.data "interface=${conname}"
#nmimport amneziawg /etc/VPN/configs/nmcli/${conname}.conf
#nmcli connection import type amneziawg file /etc/amnezia/amneziawg/awg3.conf
#nmcli connection import type amneziawg file awg-tun0.conf

nmdown ${conname}
nmdel ${conname}
nmimport amneziawg /etc/VPN/configs/nmcli/${conname}.conf
#nmimport amneziawg /etc/VPN/configs/nmcli/awg-tun0.conf
#nmcli connection modify ${conname} vpn.data "interface=${conname}"
#nmcli -c yes con modify ${conname} +vpn.data "interface=${conname}"
nmmod ${conname} +connection.interface-name ${conname}
#sed -i 's/^uuid=.*/uuid=deadbeef-0000-0000-0000-000000000000/' /etc/NetworkManager/system-connections/${conname}.nmconnection
#chmod 600 /etc/NetworkManager/system-connections/${conname}.nmconnection
nmup ${conname}

#journalctl -xe NM_CONNECTION=${conname} + NM_DEVICE=eth0
