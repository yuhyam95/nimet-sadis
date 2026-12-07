#!/bin/sh
set -eu

DEPLOY_DIR=${DEPLOY_DIR:-/opt/nimet-sadis}
RELEASES_DIR="$DEPLOY_DIR/releases"
CURRENT_LINK="$DEPLOY_DIR/current"
SERVICE_NAME=nimet-sadis.service
HEALTH_URL=${HEALTH_URL:-http://127.0.0.1:3000/api/health}

if [ -z "${ARTIFACT:-}" ] || [ ! -f "$ARTIFACT" ]; then
  echo "ARTIFACT must point to an uploaded release archive." >&2
  exit 1
fi

if [ -z "${RELEASE_ID:-}" ] || ! echo "$RELEASE_ID" | grep -Eq '^[A-Za-z0-9._-]+$'; then
  echo "RELEASE_ID must contain only letters, numbers, dots, underscores, or hyphens." >&2
  exit 1
fi

release_dir="$RELEASES_DIR/$RELEASE_ID"
next_link="$DEPLOY_DIR/.current-$RELEASE_ID"

mkdir -p "$RELEASES_DIR"
if [ -e "$release_dir" ]; then
  active_release=$(readlink -f "$CURRENT_LINK" 2>/dev/null || true)
  if [ "$active_release" = "$release_dir" ]; then
    if curl --fail --silent --max-time 5 "$HEALTH_URL" >/dev/null; then
      rm -f "$ARTIFACT"
      echo "Release already active and healthy: $RELEASE_ID"
      exit 0
    fi
    echo "Release $RELEASE_ID is active but unhealthy; deploy a new commit to preserve rollback safety." >&2
    exit 1
  fi
  rm -rf -- "$release_dir"
fi

mkdir "$release_dir"
tar -xzf "$ARTIFACT" -C "$release_dir"
if [ ! -f "$release_dir/server.js" ]; then
  echo "Release archive does not contain server.js." >&2
  exit 1
fi

# The first CI deployment may inherit a manually deployed real directory.
# Preserve it as a rollback release, then switch current to an atomic symlink.
if [ -d "$CURRENT_LINK" ] && [ ! -L "$CURRENT_LINK" ]; then
  manual_release="$RELEASES_DIR/manual-before-$RELEASE_ID"
  mv "$CURRENT_LINK" "$manual_release"
  ln -s "$manual_release" "$CURRENT_LINK"
fi

previous_release=$(readlink -f "$CURRENT_LINK" 2>/dev/null || true)

activate() {
  target=$1
  rm -f "$next_link"
  ln -s "$target" "$next_link"
  mv -Tf "$next_link" "$CURRENT_LINK"
}

rollback() {
  echo "Deployment failed; rolling back." >&2
  if [ -n "$previous_release" ] && [ -d "$previous_release" ]; then
    activate "$previous_release"
    sudo systemctl restart "$SERVICE_NAME"
  else
    sudo systemctl stop "$SERVICE_NAME" || true
  fi
}

trap 'rollback; exit 1' HUP INT TERM
activate "$release_dir"

if ! sudo systemctl restart "$SERVICE_NAME"; then
  rollback
  exit 1
fi

attempt=0
while [ "$attempt" -lt 24 ]; do
  if curl --fail --silent --show-error --max-time 5 "$HEALTH_URL" >/dev/null; then
    trap - HUP INT TERM
    rm -f "$ARTIFACT"
    echo "Deployment healthy: $RELEASE_ID"
    exit 0
  fi
  attempt=$((attempt + 1))
  sleep 5
done

sudo systemctl status "$SERVICE_NAME" --no-pager >&2 || true
sudo journalctl -u "$SERVICE_NAME" --no-pager -n 100 >&2 || true
rollback
exit 1
