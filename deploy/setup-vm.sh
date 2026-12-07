#!/bin/sh
set -eu

# Complete NiMet-SADIS host bootstrap for Ubuntu 20.04/22.04/24.04 or Debian 12.
# Run from this directory as an existing sudo-enabled SSH deployment user:
#   sudo DOMAIN=sadis.example.gov ./setup-vm.sh

if [ "$(id -u)" -ne 0 ]; then
  echo "Run this script with sudo." >&2
  exit 1
fi

DOMAIN=${DOMAIN:-}
DEPLOY_USER=${DEPLOY_USER:-${SUDO_USER:-}}
APP_DB=${APP_DB:-nimet_sadis_db}
MONGO_APP_USER=${MONGO_APP_USER:-nimet_sadis}
INSTALL_MONGODB=${INSTALL_MONGODB:-1}
ENV_FILE=/etc/nimet-sadis.env
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ -z "$DOMAIN" ] || ! echo "$DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$'; then
  echo "Set DOMAIN to a valid public hostname." >&2
  exit 1
fi

if [ -z "$DEPLOY_USER" ] || [ "$DEPLOY_USER" = root ] || ! id "$DEPLOY_USER" >/dev/null 2>&1; then
  echo "Run via sudo from the non-root SSH deployment account, or set DEPLOY_USER to an existing non-root user." >&2
  exit 1
fi

if ! echo "$APP_DB" | grep -Eq '^[A-Za-z0-9_-]+$' || ! echo "$MONGO_APP_USER" | grep -Eq '^[A-Za-z0-9_-]+$'; then
  echo "APP_DB and MONGO_APP_USER may contain only letters, numbers, underscores, and hyphens." >&2
  exit 1
fi

. /etc/os-release
case "${ID}:${VERSION_CODENAME:-}" in
  ubuntu:focal|ubuntu:jammy|ubuntu:noble)
    mongo_repo="https://repo.mongodb.org/apt/ubuntu"
    mongo_component="multiverse"
    ;;
  debian:bookworm)
    mongo_repo="https://repo.mongodb.org/apt/debian"
    mongo_component="main"
    ;;
  *)
    echo "Unsupported OS: ${PRETTY_NAME:-unknown}. Use Ubuntu 20.04/22.04/24.04 or Debian 12." >&2
    exit 1
    ;;
esac

export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl gnupg openssl nginx certbot python3-certbot-nginx sudo

echo "Installing Node.js 22..."
install -d -m 0755 /usr/share/keyrings
curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key \
  | gpg --dearmor --yes -o /usr/share/keyrings/nodesource.gpg
chmod a+r /usr/share/keyrings/nodesource.gpg
architecture=$(dpkg --print-architecture)
case "$architecture" in
  amd64|arm64) ;;
  *)
    echo "Unsupported CPU architecture: $architecture" >&2
    exit 1
    ;;
esac
if [ "$ID" = debian ] && [ "$architecture" != amd64 ]; then
  echo "MongoDB 8.0 Community Edition on Debian 12 requires amd64." >&2
  exit 1
fi
printf 'deb [arch=%s signed-by=/usr/share/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main\n' "$architecture" \
  > /etc/apt/sources.list.d/nodesource.list
apt-get update
apt-get install -y nodejs

node_major=$(node -p "Number(process.versions.node.split('.')[0])")
if [ "$node_major" -ne 22 ]; then
  echo "Expected Node.js 22; installed $(node --version)." >&2
  exit 1
fi

mongodb_uri=${MONGODB_URI:-}
if [ "$INSTALL_MONGODB" = 1 ]; then
  echo "Installing MongoDB 8.0 Community Edition..."
  curl -fsSL https://pgp.mongodb.com/server-8.0.asc \
    | gpg --dearmor --yes -o /usr/share/keyrings/mongodb-server-8.0.gpg
  chmod a+r /usr/share/keyrings/mongodb-server-8.0.gpg
  printf 'deb [arch=%s signed-by=/usr/share/keyrings/mongodb-server-8.0.gpg] %s %s/mongodb-org/8.0 %s\n' \
    "$architecture" "$mongo_repo" "$VERSION_CODENAME" "$mongo_component" \
    > /etc/apt/sources.list.d/mongodb-org-8.0.list
  apt-get update
  apt-get install -y mongodb-org
  systemctl enable --now mongod

  if ! grep -Eq '^[[:space:]]*bindIp:[[:space:]].*127\.0\.0\.1' /etc/mongod.conf; then
    echo "MongoDB is not explicitly bound to localhost in /etc/mongod.conf; refusing to continue." >&2
    exit 1
  fi

  if [ -f "$ENV_FILE" ] && grep -q '^MONGODB_URI=' "$ENV_FILE"; then
    mongodb_uri=$(sed -n 's/^MONGODB_URI=//p' "$ENV_FILE" | head -n 1)
    echo "Keeping the existing MongoDB application credentials from $ENV_FILE."
  else
    if grep -Eq '^[[:space:]]*authorization:[[:space:]]*enabled' /etc/mongod.conf; then
      echo "MongoDB authentication is already enabled but $ENV_FILE has no credentials." >&2
      echo "Set MONGODB_URI and rerun with INSTALL_MONGODB=0." >&2
      exit 1
    fi
    if grep -Eq '^[[:space:]]*security:' /etc/mongod.conf; then
      echo "An existing MongoDB security configuration was found; refusing to modify it automatically." >&2
      exit 1
    fi

    mongo_password=${MONGO_APP_PASSWORD:-$(openssl rand -hex 32)}
    if ! echo "$mongo_password" | grep -Eq '^[A-Za-z0-9._~-]+$'; then
      echo "MONGO_APP_PASSWORD contains URI-unsafe characters. Use letters, numbers, dot, underscore, tilde, or hyphen." >&2
      exit 1
    fi

    mongosh --quiet --eval "const d=db.getSiblingDB('$APP_DB'); d.createUser({user:'$MONGO_APP_USER',pwd:'$mongo_password',roles:[{role:'readWrite',db:'$APP_DB'}]});"
    printf '\nsecurity:\n  authorization: enabled\n' >> /etc/mongod.conf
    systemctl restart mongod
    mongodb_uri="mongodb://$MONGO_APP_USER:$mongo_password@127.0.0.1:27017/$APP_DB?authSource=$APP_DB"
  fi
elif [ -z "$mongodb_uri" ]; then
  echo "Set MONGODB_URI when INSTALL_MONGODB=0." >&2
  exit 1
fi

echo "Creating the application service and release directories..."
if ! id nimet-sadis >/dev/null 2>&1; then
  useradd --system --home /opt/nimet-sadis --shell /usr/sbin/nologin nimet-sadis
fi
install -d -o "$DEPLOY_USER" -g "$DEPLOY_USER" -m 0755 /opt/nimet-sadis
install -d -o "$DEPLOY_USER" -g "$DEPLOY_USER" -m 0755 /opt/nimet-sadis/releases /opt/nimet-sadis/incoming
install -m 0644 "$SCRIPT_DIR/nimet-sadis.service" /etc/systemd/system/nimet-sadis.service

if [ ! -f "$ENV_FILE" ]; then
  umask 077
  {
    printf 'MONGODB_URI=%s\n' "$mongodb_uri"
    printf 'DB_NAME=%s\n' "$APP_DB"
    printf 'SSO_CHECK_USER_URL=https://edms.nimet.gov.ng/api/sadis/checkuser\n'
    printf 'SSO_VERIFY_USER_URL=https://edms.nimet.gov.ng/api/sadis/verifyuser\n'
    printf 'INITIAL_ADMIN_PASSWORD=\n'
  } > "$ENV_FILE"
  chmod 0600 "$ENV_FILE"
else
  echo "Keeping existing $ENV_FILE."
fi

echo "Installing the Nginx site..."
sed "s/__DOMAIN__/$DOMAIN/g" "$SCRIPT_DIR/nginx.conf" > /etc/nginx/sites-available/nimet-sadis
ln -sfn /etc/nginx/sites-available/nimet-sadis /etc/nginx/sites-enabled/nimet-sadis
rm -f /etc/nginx/sites-enabled/default

cat > /etc/sudoers.d/nimet-sadis-deploy <<EOF
$DEPLOY_USER ALL=(root) NOPASSWD: /usr/bin/systemctl restart nimet-sadis.service, /usr/bin/systemctl stop nimet-sadis.service, /usr/bin/systemctl status nimet-sadis.service --no-pager, /usr/bin/journalctl -u nimet-sadis.service --no-pager -n 100
EOF
chmod 0440 /etc/sudoers.d/nimet-sadis-deploy
visudo -cf /etc/sudoers.d/nimet-sadis-deploy

systemctl daemon-reload
systemctl enable nimet-sadis.service
systemctl enable --now nginx
nginx -t
systemctl reload nginx

if command -v ufw >/dev/null 2>&1 && ufw status | grep -q '^Status: active'; then
  ufw allow 'Nginx Full'
fi

echo
echo "Server dependencies installed successfully."
echo "Node: $(node --version)"
echo "Nginx: $(nginx -v 2>&1)"
if [ "$INSTALL_MONGODB" = 1 ]; then
  echo "MongoDB: $(mongod --version | sed -n '1p')"
fi
echo "Environment: $ENV_FILE"
echo "Next: confirm DNS for $DOMAIN, then run enable-tls.sh."
