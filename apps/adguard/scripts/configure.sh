#!/bin/bash
# Applies AdGuard's settings, blocklists and DNS rewrites through its API (README step 4). Safe to run again:
# it overwrites the settings below and adds missing lists and rewrites; it never removes any.
#
#   ./scripts/configure.sh
#
# AdGuard must be running with its own login off (as setup.sh leaves it).
# To change a setting for good, edit it here and run the script again.
set -euo pipefail

# --- settings ----------------------------------------------------------------
# One list per line: "name|url". The AdGuard DNS filter is already there on a new install.
blocklists=(
    "AdGuard DNS filter|https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt"
    "HaGeZi's Pro++ Blocklist|https://adguardteam.github.io/HostlistsRegistry/assets/filter_51.txt"
    "HaGeZi's Allowlist Referral|https://adguardteam.github.io/HostlistsRegistry/assets/filter_45.txt"
    "Dandelion Sprout's Anti-Malware List|https://adguardteam.github.io/HostlistsRegistry/assets/filter_12.txt"
    "HaGeZi's DynDNS Blocklist|https://adguardteam.github.io/HostlistsRegistry/assets/filter_54.txt"
    "HaGeZi's Encrypted DNS/VPN/TOR/Proxy Bypass|https://adguardteam.github.io/HostlistsRegistry/assets/filter_52.txt"
    "ShadowWhisperer's Malware List|https://adguardteam.github.io/HostlistsRegistry/assets/filter_42.txt"
)
# DNS rewrites, one per line: "domain|answer".
rewrites=(
    "printer.local|192.168.0.250"
    "printer.lazar|192.168.0.250"
)
dns_config='{
  "upstream_dns": ["https://dns10.quad9.net/dns-query", "https://cloudflare-dns.com/dns-query"],
  "upstream_mode": "parallel",
  "fallback_dns": ["9.9.9.10", "1.1.1.1"],
  "dnssec_enabled": true,
  "cache_optimistic": true
}'
querylog_days=1
stats_days=7

# --- API ---------------------------------------------------------------------
cd "$(dirname "$0")/.."
docker=${DOCKER:-sudo docker}
url=http://adguard:3000/control

# The web interface is only reachable on the compose network.
net=${AGH_NETWORK:-}
if [ -z "$net" ]; then
    net=$($docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}}{{end}}' \
        "$($docker compose ps -q adguard)")
fi
agh() { $docker run --rm --network "$net" curlimages/curl:8.10.1 -sS --max-time 60 "$@"; }
send() {  # METHOD PATH JSON
    agh --fail-with-body -X "$1" -H 'Content-Type: application/json' -d "$3" "$url/$2" >/dev/null
}

ready=no
for _ in $(seq 30); do
    if agh -f "$url/status" >/dev/null 2>&1; then ready=yes; break; fi
    sleep 2
done
if [ $ready = no ]; then
    echo "FAIL    AdGuard's API doesn't answer (is it running, with its own login off?)" >&2
    exit 1
fi

send POST dns_config "$dns_config"
echo "ok      DNS settings"

send PUT querylog/config/update \
    '{"enabled":true,"anonymize_client_ip":true,"ignored":[],"interval":'$((querylog_days * 86400000))'}'
echo "ok      query log kept $querylog_days days, client IPs anonymized"
send PUT stats/config/update \
    '{"enabled":true,"ignored":[],"interval":'$((stats_days * 86400000))'}'
echo "ok      statistics kept $stats_days days"

existing=$(agh -f "$url/filtering/status")
for entry in "${blocklists[@]}"; do
    name=${entry%%|*}
    list=${entry#*|}
    if [[ $existing == *"\"$list\""* ]]; then
        echo "keep    $name"
    else
        send POST filtering/add_url '{"name":"'"$name"'","url":"'"$list"'","whitelist":false}'
        echo "ok      $name added"
    fi
done

existing=$(agh -f "$url/rewrite/list")
for entry in "${rewrites[@]}"; do
    domain=${entry%%|*}
    answer=${entry#*|}
    if jq -e --arg d "$domain" --arg a "$answer" 'any(.[]; .domain == $d and .answer == $a)' \
        <<<"$existing" >/dev/null; then
        echo "keep    $domain -> $answer"
    else
        send POST rewrite/add '{"domain":"'"$domain"'","answer":"'"$answer"'","enabled":true}'
        echo "ok      $domain -> $answer added"
    fi
done
