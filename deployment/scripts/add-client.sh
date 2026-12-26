#!/usr/bin/env bash
# usage: scripts/add-client.sh <client> <https_port> <http_port> <backend_url>
# e.g.   scripts/add-client.sh acme 8301 8302 http://acme-backend:8090
set -euo pipefail
cd "$(dirname "$0")/.."
C="$1"; HTTPS="$2"; HTTP="$3"; BACKEND="$4"
HOST="${C}.api.vegamaps.tech"

cat > "gateway/clients/${C}.env" <<ENV
CLIENT=${C}
APIM_VERSION=4.7.0
CP_HOST=apim-cp
GW_HTTPS_PORT=${HTTPS}
GW_HTTP_PORT=${HTTP}
ENV

gateway/create-gateway.sh "$C"

cat > "proxy/clients/${C}.caddy" <<CADDY
${HOST} {
	reverse_proxy https://gw-${C}:8243 {
		transport http {
			tls_insecure_skip_verify
		}
	}
}
CADDY
docker exec caddy caddy reload --config /etc/caddy/Caddyfile || echo "caddy not running yet"

cat > "apictl/params/${C}.yaml" <<PARAMS
environments:
  - name: cp
    configs:
      endpoints:
        production:
          url: ${BACKEND}
      deploymentEnvironments:
        - displayOnDevportal: true
          deploymentEnvironment: gw-${C}
          deploymentVhost: ${HOST}
PARAMS

echo
echo "MANUAL STEP: in the Admin Portal create gateway environment 'gw-${C}'"
echo "  service_url https://gw-${C}:9443/services/ , vhost host ${HOST}"
echo "Then run:"
echo "  apictl import api -f apictl/projects/vegamaps-public-api -e cp --params apictl/params/${C}.yaml"
