#!/usr/bin/env bash
# Adds the Messages WebSocket location (/ws/messaging) to the live
# shop.ai.co.zw nginx site, which certbot has already edited (so
# install-nginx.sh will not overwrite it). Safe to run more than once.
# Run on the server:  sudo bash ~/superapp/deploy/add-messaging-ws.sh
# Backs the site file up first; if `nginx -t` fails the backup is restored
# and nothing is reloaded.
set -euo pipefail

SITE=/etc/nginx/sites-available/shop.ai.co.zw

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo." >&2
  exit 1
fi
if grep -q 'location = /ws/messaging' "$SITE"; then
  echo "Already present; nothing to do."
  exit 0
fi

BACKUP="$SITE.bak-$(date +%Y%m%d%H%M%S)"
cp -p "$SITE" "$BACKUP"

# Insert before the first "location /uploads/" (inside the HTTPS server block).
python3 - "$SITE" <<'PY'
import sys
path = sys.argv[1]
s = open(path).read()
anchor = "    location /uploads/ {"
block = """    # Messaging WebSocket. Long-lived, so the read timeout is well above the
    # server's 30 s ping interval. The token is sent in the first frame, never
    # in the URL, so access logs hold no credentials.
    location = /ws/messaging {
        proxy_pass http://127.0.0.1:5000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 120s;
        proxy_send_timeout 120s;
    }

"""
if anchor not in s:
    sys.exit("anchor 'location /uploads/' not found")
open(path, "w").write(s.replace(anchor, block + anchor, 1))
PY

if ! nginx -t; then
  echo "nginx config test failed; restoring $BACKUP. Nothing was reloaded." >&2
  cp -p "$BACKUP" "$SITE"
  exit 1
fi
systemctl reload nginx
echo "Done: wss://shop.ai.co.zw/ws/messaging is proxied. Backup: $BACKUP"
