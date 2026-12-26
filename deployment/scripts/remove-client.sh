#!/usr/bin/env bash
# usage: scripts/remove-client.sh <client>
set -euo pipefail
cd "$(dirname "$0")/.."
C="$1"
docker compose -p "gw-${C}" --env-file "gateway/clients/${C}.env" down
rm -f "proxy/clients/${C}.caddy"
docker exec caddy caddy reload --config /etc/caddy/Caddyfile || true
echo "Removed gw-${C}. Delete the environment in the Admin Portal and the API deployment via apictl."
