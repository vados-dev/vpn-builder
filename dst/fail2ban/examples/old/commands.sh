#!/bin/bash

SERVICE=fail2ban
OPTIONS=${1:-"--help"}

red='\033[0;31m'
green='\033[0;32m'
yell='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m'

CURRENT_DIR=$(
    cd "$(dirname "$0")" || exit
    pwd
)
set -o pipefail
# Flags

fail2ban-client banned

fail2ban-client status
#fail2ban-client status <имя правила>
