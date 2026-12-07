#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this script with sudo." >&2
  exit 1
fi

DOMAIN=${DOMAIN:-}
EMAIL=${EMAIL:-}

if [ -z "$DOMAIN" ] || ! echo "$DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$'; then
  echo "Set DOMAIN to the hostname configured in Nginx." >&2
  exit 1
fi

if [ -z "$EMAIL" ]; then
  echo "Set EMAIL to the certificate renewal contact address." >&2
  exit 1
fi

nginx -t
certbot --nginx \
  --domain "$DOMAIN" \
  --email "$EMAIL" \
  --agree-tos \
  --non-interactive \
  --redirect

nginx -t
systemctl reload nginx
certbot renew --dry-run

echo "HTTPS enabled and renewal verified for $DOMAIN."
