#!/usr/bin/env bash
# Quick health check for the Amigos calling server. Run:  bash status.sh
set -u

ok()   { printf '  \033[32mOK\033[0m    %s\n' "$1"; }
bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; }

echo "Amigos calling server"

if systemctl is-active --quiet livekit; then ok "livekit service is running"
else bad "livekit service is not running  (sudo systemctl restart livekit)"; fi

if curl -fs --max-time 5 http://127.0.0.1:7880 >/dev/null; then ok "signalling answers on 127.0.0.1:7880"
else bad "signalling does not answer on 127.0.0.1:7880"; fi

DOMAIN="$(sudo grep -B1 'reverse_proxy 127.0.0.1:7880' /etc/caddy/Caddyfile 2>/dev/null | head -n1 | awk '{print $1}')"
if [ -n "$DOMAIN" ] && curl -fs --max-time 10 "https://$DOMAIN" >/dev/null; then ok "TLS front door: wss://$DOMAIN"
else bad "TLS front door not reachable (${DOMAIN:-no Caddy site found})"; fi

for rule in "udp 7882" "tcp 7881"; do
  set -- $rule
  if sudo iptables -C INPUT -p "$1" --dport "$2" -j ACCEPT 2>/dev/null; then ok "firewall on this VM allows $1/$2"
  else bad "firewall on this VM blocks $1/$2  (bash open-ports.sh)"; fi
done

echo "  note  Oracle's security list must ALSO allow UDP 7882 and TCP 7881 (console)."
echo "  mem   $(ps -o rss= -C livekit-server | awk '{printf "%.0f MB", $1/1024}') used by livekit"
