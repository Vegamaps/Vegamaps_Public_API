#!/usr/bin/env bash
# usage: ./create-gateway.sh <client>
set -euo pipefail
cd "$(dirname "$0")"
C="$1"; ENVF="clients/${C}.env"
[ -f "$ENVF" ] || { echo "missing $ENVF"; exit 1; }
set -a; source "$ENVF"; set +a
mkdir -p "rendered/${C}"
sed -e "s/\${CLIENT}/${CLIENT}/g" -e "s/\${CP_HOST}/${CP_HOST}/g" \
  deployment.toml.tmpl > "rendered/${C}/deployment.toml"
docker network inspect apim-net >/dev/null 2>&1 || docker network create apim-net
cp Dockerfile.gw "rendered/${C}/Dockerfile"
docker compose -p "gw-${C}" --env-file "$ENVF" up -d --build
echo "gw-${C} up on https port ${GW_HTTPS_PORT}, http port ${GW_HTTP_PORT}"
