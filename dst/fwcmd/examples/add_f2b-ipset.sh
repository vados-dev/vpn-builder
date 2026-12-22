#!/usr/bin/env bash

SET_NAME="fw-blacklist"
LOG_PREFIX="f2ban-BLOCKED"
F2B_DIR="/var/lib/fail2ban"
F2B_BLOCKLIST="${F2B_DIR:-/var/lib/fail2ban}/fw-blocklist.txt"
F2B_EXPIRY="/var/lib/fail2ban/fw-expiry.txt"
F2B_RULE="rule source ipset='$SET_NAME' log prefix='[${LOG_PREFIX}] ' level='info' drop" >/dev/null 2>&1 || true

WHITELIST_FILE="${F2B_DIR:-/var/lib/fail2ban}/fw-whitelist.txt"



#fwcmd --ipset="$SET_NAME" --add-entry="$ip" >/dev/null 2>&1 || true
#ipset add "$SET_NAME" "$ip" -exist >/dev/null 2>&1 || true
#fwcmd --ipset="$SET_NAME" --remove-entry="$ip" >/dev/null 2>&1 || true
#ipset del "$SET_NAME" "$ip" >/dev/null 2>&1 || true


#ipset create "$SET_NAME" hash:net maxelem 1000000 -exist
#ipset create "$SET_NAME" hash:ip comment maxelem 65536 2>/dev/null || true


#fwperm --delete-ipset="$SET_NAME"
#fwperm --new-ipset="$SET_NAME" --type=hash:ip


echo "INFO" "Preparing Firewalld IPSets (Bypassing DBus limitations)..."

# 1. Clean old rules quietly

fwperm --remove-rich-rule="rule source ipset='$SET_NAME' log prefix='[${LOG_PREFIX}] ' level='info' drop" >/dev/null 2>&1 || true
fwperm --delete-ipset="$SET_NAME" >/dev/null 2>&1 || true

# 2. Create ALL empty XMLs first ipset — только если отсутствует
if ! fwcmd --ipset="$SET_NAME" --get-entries >/dev/null 2>&1; then
    mkdir -p /etc/firewalld/ipsets
    cat > "/etc/firewalld/ipsets/${SET_NAME}.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<ipset type="hash:ip">
  <option name="family" value="inet"/>
  <option name="maxelem" value="65536"/>
</ipset>
EOF
    fwreload >/dev/null 2>&1 || true
fi

#-> STRICT WHITELIST SYNCHRONIZATION (ANTI-GHOST RULES)
#echo "INFO" "Synchronizing Whitelist with Firewalld memory..."
# 1. Hunt and destroy ALL existing priority rules in permanent memory
# 2. rich rule — идемпотентно

while IFS= read -r rule; do
    if [[ "$F2B_RULE" == *"priority=\"-100\""* ]] || [[ "$F2B_RULE" == *"priority=\"-32000\""* ]]; then
        fwperm --remove-rich-rule="$F2B_RULE" >/dev/null 2>&1 || true
    fi
done < <(fwperm --list-rich-rules 2>/dev/null || true)

# 2. Re-inject ONLY the IPs that are currently in the text file
if [[ -s "$WHITELIST_FILE" ]]; then
    while IFS= read -r wl_ip; do
        [[ -z "$wl_ip" ]] && continue
        # Clean up any old unprioritized legacy rule if it exists
        fwperm --remove-rich-rule="rule family='ipv4' source address='$wl_ip' accept" >/dev/null 2>&1 || true

        # Inject the new prioritized rule (-32000 guarantees absolute top execution)
        fwperm --add-rich-rule="rule priority='-32000' family='ipv4' source address='$wl_ip' accept" >/dev/null 2>&1 || true
    done <"$WHITELIST_FILE"
fi
# ----------------------------------------------------------------

# 4. Add all Rich Rules
fwperm --add-rich-rule="rule source ipset='$SET_NAME' log prefix='[${LOG_PREFIX}] ' level='info' drop" >/dev/null 2>&1 || true

#-> LAYER 3 STRUCTURAL ANOMALY MITIGATION (RAW TABLE)
# Direct rules apply at the PREROUTING raw level (bypassing conntrack)
# 1. Surgically remove existing SysWarden rules to guarantee idempotency without flushing admin rules
fwdirect --remove-rule ipv4 raw PREROUTING 0 -i lo -j ACCEPT >/dev/null 2>&1 || true
fwdirect --remove-rule ipv4 raw PREROUTING 0 -s 127.0.0.0/8 -j ACCEPT >/dev/null 2>&1 || true
fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG NONE -j DROP >/dev/null 2>&1 || true
fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG FIN,SYN,RST,PSH,ACK,URG -j DROP >/dev/null 2>&1 || true
fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN FIN,SYN -j DROP >/dev/null 2>&1 || true
fwdirect --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags SYN,RST SYN,RST -j DROP >/dev/null 2>&1 || true

# 2. Critical bypass for local loopback proxies (prevents internal routing self-DDoS)
fwdirect --add-rule ipv4 raw PREROUTING 0 -i lo -j ACCEPT >/dev/null 2>&1 || true
fwdirect --add-rule ipv4 raw PREROUTING 0 -s 127.0.0.0/8 -j ACCEPT >/dev/null 2>&1 || true

# 3. Drop forged TCP packets (RFC 793 Violations) natively
fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG NONE -j DROP >/dev/null 2>&1 || true
fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG FIN,SYN,RST,PSH,ACK,URG -j DROP >/dev/null 2>&1 || true
fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN FIN,SYN -j DROP >/dev/null 2>&1 || true
fwdirect --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags SYN,RST SYN,RST -j DROP >/dev/null 2>&1 || true
# --------------------------------------------------------------------

fwreload >/dev/null 2>&1 || true

# --- ZERO TRUST: DYNAMIC ALLOW & CATCH-ALL DROP
# Firewalld uses Zones. We dynamically force the target of the active default zone to DROP.
# This acts as our Catch-All (Priority Guillotine).
# 3. Zero Trust — permanent, тогда переживёт любой reload
local ACTIVE_ZONE
ACTIVE_ZONE=$(fwcmd --get-default-zone 2>/dev/null || echo "external")
fwperm --zone="$ACTIVE_ZONE" --set-target=DROP >/dev/null 2>&1 || true

# Explicitly allow discovered services to override the DROP target
fwperm --zone="$ACTIVE_ZONE" --add-port="${SSH_PORT:-22}/tcp" >/dev/null 2>&1 || true

if [[ -n "$ACTIVE_PORTS" ]] && [[ "$ACTIVE_PORTS" != "none" ]]; then
    for port in $(echo "$ACTIVE_PORTS" | tr ',' ' '); do
        # HOTFIX: Use dynamic ACTIVE_ZONE instead of hardcoded public
        fwperm --zone="$ACTIVE_ZONE" --add-port="${port}/tcp" >/dev/null 2>&1 || true
        # QUIC / HTTP3 Support: Open UDP if port 443 is active
        if [[ "$port" == "443" ]]; then
            fwperm --zone="$ACTIVE_ZONE" --add-port="443/udp" >/dev/null 2>&1 || true
        fi
    done
fi

# Ensure Firewalld DenyLogs are active so Fail2ban can catch the drops
fwcmd --set-log-allow=all >/dev/null 2>&1 || true

echo "Загрузка rules в kernel (может занять до 30 секунд)..."
fwreload >/dev/null 2>&1 || true
echo "Firewalld rules применены."
