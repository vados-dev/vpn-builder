#!/usr/bin/env bash

SET_NAME="fw-blacklist"
LOG_PREFIX="f2ban-BLOCKED"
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

        # 2. Create ALL empty XMLs first
        mkdir -p /etc/firewalld/ipsets
        cat <<EOF >"/etc/firewalld/ipsets/${SET_NAME}.xml"
<?xml version="1.0" encoding="utf-8"?>
<ipset type="hash:net">
  <option name="family" value="inet"/>
  <option name="maxelem" value="1000000"/>
</ipset>
EOF


# 3. Fast reload to register empty sets
fwreload >/dev/null 2>&1 || true

# --- FIX: STRICT WHITELIST SYNCHRONIZATION (ANTI-GHOST RULES) ---
#echo "INFO" "Synchronizing Whitelist with Firewalld memory..."
# 1. Hunt and destroy ALL existing priority rules in permanent memory
#while IFS= read -r rule; do
#    if [[ "$rule" == *"priority=\"-100\""* ]] || [[ "$rule" == *"priority=\"-32000\""* ]]; then
#        fwperm --remove-rich-rule="$rule" >/dev/null 2>&1 || true
#    fi
#done < <(fwperm --list-rich-rules 2>/dev/null || true)

# 2. Re-inject ONLY the IPs that are currently in the text file
#if [[ -s "$WHITELIST_FILE" ]]; then
#    while IFS= read -r wl_ip; do
#        [[ -z "$wl_ip" ]] && continue
#        # Clean up any old unprioritized legacy rule if it exists
#        fwperm --remove-rich-rule="rule family='ipv4' source address='$wl_ip' accept" >/dev/null 2>&1 || true

        # Inject the new prioritized rule (-32000 guarantees absolute top execution)
#        fwperm --add-rich-rule="rule priority='-32000' family='ipv4' source address='$wl_ip' accept" >/dev/null 2>&1 || true
#    done <"$WHITELIST_FILE"
#fi
# ----------------------------------------------------------------

# 4. Add all Rich Rules
fwperm --add-rich-rule="rule source ipset='$SET_NAME' log prefix='[${LOG_PREFIX}] ' level='info' drop" >/dev/null 2>&1 || true

# --- SYSWARDEN: LAYER 3 STRUCTURAL ANOMALY MITIGATION (RAW TABLE) ---
# Direct rules apply at the PREROUTING raw level (bypassing conntrack)
# 1. Surgically remove existing SysWarden rules to guarantee idempotency without flushing admin rules
fwperm --direct --remove-rule ipv4 raw PREROUTING 0 -i lo -j ACCEPT >/dev/null 2>&1 || true
fwperm --direct --remove-rule ipv4 raw PREROUTING 0 -s 127.0.0.0/8 -j ACCEPT >/dev/null 2>&1 || true
fwperm --direct --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG NONE -j DROP >/dev/null 2>&1 || true
fwperm --direct --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG FIN,SYN,RST,PSH,ACK,URG -j DROP >/dev/null 2>&1 || true
fwperm --direct --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN FIN,SYN -j DROP >/dev/null 2>&1 || true
fwperm --direct --remove-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags SYN,RST SYN,RST -j DROP >/dev/null 2>&1 || true

# 2. Critical bypass for local loopback proxies (prevents internal routing self-DDoS)
fwperm --direct --add-rule ipv4 raw PREROUTING 0 -i lo -j ACCEPT >/dev/null 2>&1 || true
fwperm --direct --add-rule ipv4 raw PREROUTING 0 -s 127.0.0.0/8 -j ACCEPT >/dev/null 2>&1 || true

# 3. Drop forged TCP packets (RFC 793 Violations) natively
fwperm --direct --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG NONE -j DROP >/dev/null 2>&1 || true
fwperm --direct --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN,RST,PSH,ACK,URG FIN,SYN,RST,PSH,ACK,URG -j DROP >/dev/null 2>&1 || true
fwperm --direct --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags FIN,SYN FIN,SYN -j DROP >/dev/null 2>&1 || true
fwperm --direct --add-rule ipv4 raw PREROUTING 1 -p tcp --tcp-flags SYN,RST SYN,RST -j DROP >/dev/null 2>&1 || true
# --------------------------------------------------------------------

fwreload >/dev/null 2>&1 || true

# --- ZERO TRUST: DYNAMIC ALLOW & CATCH-ALL DROP ---
# Firewalld uses Zones. We dynamically force the target of the active default zone to DROP.
# This acts as our Catch-All (Priority Guillotine).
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
#fwcmd --set-log-allow=all >/dev/null 2>&1 || true

echo "INFO" "Loading rules into kernel (This may take up to 30s)..."
fwreload >/dev/null 2>&1 || true
echo "INFO" "Firewalld rules applied."

# --------------------------------------------------
