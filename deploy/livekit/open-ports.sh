#!/usr/bin/env bash
# Opens the two media ports LiveKit needs on the VM's own firewall (iptables).
# Run this yourself on the server:   bash open-ports.sh
#
# You must ALSO add the same two ingress rules in the Oracle Cloud console:
#   Networking → Virtual cloud networks → <your VCN> → Security Lists →
#   Default Security List → Add Ingress Rules
#     Source 0.0.0.0/0   IP Protocol UDP   Destination port 7882
#     Source 0.0.0.0/0   IP Protocol TCP   Destination port 7881
set -euo pipefail

add_rule() {
  local proto="$1" port="$2"
  if sudo iptables -C INPUT -p "$proto" --dport "$port" -j ACCEPT 2>/dev/null; then
    echo "already open: $proto/$port"
  else
    # Insert above Oracle's default "REJECT everything else" rule.
    sudo iptables -I INPUT 5 -p "$proto" --dport "$port" -j ACCEPT
    echo "opened: $proto/$port"
  fi
}

add_rule udp 7882   # WebRTC media (all calls, multiplexed on one port)
add_rule tcp 7881   # WebRTC media fallback for networks that block UDP

# Persist across reboots.
if command -v netfilter-persistent >/dev/null 2>&1; then
  sudo netfilter-persistent save
else
  sudo sh -c 'mkdir -p /etc/iptables && iptables-save > /etc/iptables/rules.v4'
fi
echo "Done."
