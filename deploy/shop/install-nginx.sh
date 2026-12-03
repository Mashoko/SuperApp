#!/usr/bin/env bash
# Installs the shop.ai.co.zw nginx site and its HTTPS certificate.
# Run on the server:  sudo bash ~/superapp/deploy/install-nginx.sh
# Touches only shop.ai.co.zw files; the other sites are left as they are.
# nginx is reloaded only if `nginx -t` passes for the whole configuration.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
SITE=shop.ai.co.zw

if [ "$(id -u)" -ne 0 ]; then
  echo "Run with sudo." >&2
  exit 1
fi

install -m 644 "$HERE/superapp-proxy.conf" /etc/nginx/superapp-proxy.conf
# Never overwrite a site file certbot has already edited.
if [ ! -e "/etc/nginx/sites-available/$SITE" ]; then
  install -m 644 "$HERE/$SITE.nginx.conf" "/etc/nginx/sites-available/$SITE"
fi
ln -sfn "/etc/nginx/sites-available/$SITE" "/etc/nginx/sites-enabled/$SITE"

if ! nginx -t; then
  echo "nginx config test failed; removing the $SITE site again. Nothing was reloaded." >&2
  rm -f "/etc/nginx/sites-enabled/$SITE"
  exit 1
fi
systemctl reload nginx
echo "nginx reloaded with $SITE (HTTP)."

# Adds the 443 listener, the certificate and the HTTP -> HTTPS redirect.
certbot --nginx -d "$SITE" --redirect --non-interactive --keep-until-expiring
nginx -t && systemctl reload nginx
echo "Done: https://$SITE"
