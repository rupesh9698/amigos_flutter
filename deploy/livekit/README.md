# Amigos calling server (LiveKit)

Voice, video and group calls run through a self-hosted [LiveKit](https://livekit.io)
server. It is free, open source, and small enough for an Oracle **Always Free**
`VM.Standard.E2.1.Micro` (1 GB RAM).

```
phone ──wss://<host> (443, TLS via Caddy)──▶ LiveKit signalling (127.0.0.1:7880)
phone ──UDP 7882 / TCP 7881────────────────▶ LiveKit media
phone ──getLiveKitToken (Cloud Function)───▶ short-lived room token
```

## Current server

| | |
|---|---|
| Instance | `Projects Micro` — 130.210.9.91 (`ssh Oracle`) |
| Signalling URL | `wss://130.210.9.91` |
| Config | `/etc/livekit/livekit.yaml` (holds the API key pair) |
| Service | `systemctl status livekit` · logs: `journalctl -u livekit -f` |
| TLS | Caddy site block appended to `/etc/caddy/Caddyfile` (backup: `Caddyfile.bak-livekit`) |

Phones connect straight to the IP: Caddy holds a Let's Encrypt certificate
for `130.210.9.91` itself (short-lived profile, renewed automatically), so no
domain, account or DNS lookup is involved. Some mobile networks and private
DNS settings could not resolve the `sslip.io` name used before. Because phones
send no server name (SNI) to an IP, the Caddyfile's global options set
`default_sni 130.210.9.91`.

## One-time firewall step (required for media)

Signalling already works. For audio/video to flow, two ports must be open.

1. On the server:
   ```bash
   bash open-ports.sh
   ```
2. In the Oracle Cloud console → **Networking → Virtual cloud networks → your VCN →
   Security Lists → Default Security List → Add Ingress Rules**:

   | Source CIDR | Protocol | Destination port |
   |---|---|---|
   | `0.0.0.0/0` | UDP | `7882` |
   | `0.0.0.0/0` | TCP | `7881` |

## Moving to another server later

```bash
scp setup-livekit.sh open-ports.sh ubuntu@<new-ip>:~
ssh ubuntu@<new-ip> 'bash setup-livekit.sh <new-ip> && bash open-ports.sh'
```

Then put the new values in `functions/.env` (never commit that file):

```
LIVEKIT_API_KEY=<from /etc/livekit/livekit.yaml on the server>
LIVEKIT_API_SECRET=<from /etc/livekit/livekit.yaml on the server>
LIVEKIT_URL=wss://<new-ip>
```

and redeploy the functions:

```bash
firebase deploy --only functions
```

The app needs no rebuild — it asks the Cloud Function for the URL on every call.
