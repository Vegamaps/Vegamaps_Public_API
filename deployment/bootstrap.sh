#!/usr/bin/env bash
# usage: ./bootstrap.sh acme
set -euo pipefail
cd "$(dirname "$0")"
C="${1:?client name}"
set -a; source bootstrap.env; source "gateway/clients/$C.env"; set +a

CP="${CP_URL:-https://localhost:9443}"
ISSUER="https://auth.vegamaps.tech"
AUD_PROJECT="400314584457543683"
API_NAME="VegamapsAPI"; API_VER="1.0.0"
APP_NAME="${C}-gateway"; CONSUMER_KEY="${ZITADEL_CLIENT_ID%@*}"
j() { python3 -c "import sys,json;d=json.load(sys.stdin);$1"; }

echo "== 1. Gateway template"
T=gateway/deployment.toml.tmpl
grep -q "enable_outbound_auth_header" "$T" || {
  grep -q "^\[apim.oauth_config\]" "$T" \
    && sed -i.bak '/^\[apim.oauth_config\]/a remove_outbound_auth_header = false\nenable_outbound_auth_header = true' "$T" \
    || printf '\n[apim.oauth_config]\nremove_outbound_auth_header = false\nenable_outbound_auth_header = true\n' >> "$T"; }

echo "== 2. API definition has oauth2"
grep -q "oauth2" apictl/projects/vegamaps-public-api/api.yaml \
  || echo "WARN: api.yaml has no oauth2 in securityScheme"

echo "== 3. Gateway build"
./gateway/create-gateway.sh "$C"

echo "== 4. WSO2 admin token"
reg=$(curl -sk -u "$WSO2_ADMIN_USER:$WSO2_ADMIN_PASS" -H 'Content-Type: application/json' \
  -d "{\"callbackUrl\":\"http://localhost\",\"clientName\":\"bootstrap-$(date +%s)\",\"owner\":\"$WSO2_ADMIN_USER\",\"grantType\":\"client_credentials password\",\"saasApp\":true}" \
  "$CP/client-registration/v0.17/register")
RID=$(echo "$reg" | j 'print(d["clientId"])'); RSEC=$(echo "$reg" | j 'print(d["clientSecret"])')
tok() { curl -sk -u "$RID:$RSEC" -d grant_type=password -d username="$WSO2_ADMIN_USER" -d password="$WSO2_ADMIN_PASS" \
  -d "scope=$1" "$CP/oauth2/token" | j 'print(d["access_token"])'; }
ADMIN=$(tok "apim:admin")
DEV=$(tok "apim:subscribe apim:app_manage apim:sub_manage apim:api_view")

echo "== 5. Key Manager 'zitadel' (create or patch)"
KMS=$(curl -sk -H "Authorization: Bearer $ADMIN" "$CP/api/am/admin/v4/key-managers")
KMID=$(echo "$KMS" | j 'l=[x["id"] for x in d["list"] if x["name"]=="zitadel"];print(l[0] if l else "")')
if [ -n "$KMID" ]; then
  curl -sk -H "Authorization: Bearer $ADMIN" "$CP/api/am/admin/v4/key-managers/$KMID" > /tmp/km_get.json
  ISSUER="$ISSUER" python3 - <<'PY' > /tmp/km.json
import json,os
d=json.load(open('/tmp/km_get.json'))
d.update(enabled=True, availableGrantTypes=["client_credentials"], consumerKeyClaim="client_id", scopesClaim="scope",
         enableTokenGeneration=False, enableOAuthAppCreation=False, enableMapOAuthConsumerApps=True)
d["tokenValidation"]=[{"type":"JWT","enable":True,"value":{}}]
d["certificates"]={"type":"JWKS","value":os.environ["ISSUER"]+"/oauth/v2/keys"}
print(json.dumps(d))
PY
  M=PUT; U="$CP/api/am/admin/v4/key-managers/$KMID"
else
  cat > /tmp/km.json <<JSON
{"name":"zitadel","displayName":"ZITADEL","type":"default","enabled":true,"issuer":"$ISSUER",
 "availableGrantTypes":["client_credentials"],"consumerKeyClaim":"client_id","scopesClaim":"scope",
 "enableTokenGeneration":false,"enableOAuthAppCreation":false,"enableMapOAuthConsumerApps":true,
 "certificates":{"type":"JWKS","value":"$ISSUER/oauth/v2/keys"},
 "tokenValidation":[{"type":"JWT","enable":true,"value":{}}],
 "permissions":{"permissionType":"PUBLIC","roles":[]}}
JSON
  M=POST; U="$CP/api/am/admin/v4/key-managers"
fi
curl -sk -X $M -H "Authorization: Bearer $ADMIN" -H 'Content-Type: application/json' -d @/tmp/km.json "$U" -o /dev/null -w "key manager $M: %{http_code}\n"

echo "== 6. API import"
PUB=$(tok "apim:api_view apim:api_create apim:api_publish")
APIID=$(curl -sk -H "Authorization: Bearer $PUB" "$CP/api/am/publisher/v4/apis?query=name:VegamapsAPI" | j 'print(d["list"][0]["id"])')
REVS=$(curl -sk -H "Authorization: Bearer $PUB" "$CP/api/am/publisher/v4/apis/$APIID/revisions")
N=$(echo "$REVS" | j 'print(d["count"])')
if [ "$N" -ge 5 ]; then
  OLD=$(echo "$REVS" | j 'l=sorted([r for r in d["list"] if not r.get("deploymentInfo")],key=lambda r:r["createdTime"]);print(l[0]["id"] if l else "")')
  if [ -z "$OLD" ]; then echo "all 5 revisions are deployed; undeploy one in the Publisher first"; exit 1; fi
  curl -sk -X DELETE -H "Authorization: Bearer $PUB" "$CP/api/am/publisher/v4/apis/$APIID/revisions/$OLD" -o /dev/null -w "deleted revision $OLD: %{http_code}\n"
fi
( cd apictl && apictl import api --file projects/vegamaps-public-api --environment "$APICTL_ENV" --params "params/$C.yaml" --update --preserve-provider=false )

echo "== 7. App, key mapping, subscription"
dev() { curl -sk -H "Authorization: Bearer $DEV" -H 'Content-Type: application/json' "$@"; }
APPID=$(dev "$CP/api/am/devportal/v3/applications?query=$APP_NAME" | j 'l=[x["applicationId"] for x in d["list"] if x["name"]=="'"$APP_NAME"'"];print(l[0] if l else "")')
[ -z "$APPID" ] && APPID=$(dev -d "{\"name\":\"$APP_NAME\",\"throttlingPolicy\":\"Unlimited\"}" "$CP/api/am/devportal/v3/applications" | j 'print(d["applicationId"])')
dev -d "{\"consumerKey\":\"$CONSUMER_KEY\",\"keyType\":\"PRODUCTION\",\"keyManager\":\"zitadel\"}" \
  "$CP/api/am/devportal/v3/applications/$APPID/map-keys" -o /dev/null -w "map-keys: %{http_code} (409 = already mapped)\n"
APIID=$(dev "$CP/api/am/devportal/v3/apis?query=name:$API_NAME" | j 'print([x["id"] for x in d["list"] if x["version"]=="'"$API_VER"'"][0])')
dev -d "{\"applicationId\":\"$APPID\",\"apiId\":\"$APIID\",\"throttlingPolicy\":\"Unlimited\"}" \
  "$CP/api/am/devportal/v3/subscriptions" -o /dev/null -w "subscribe: %{http_code} (409 = already subscribed)\n"

echo "== 8. Smoke test"
until curl -s -o /dev/null "http://localhost:${GW_HTTP_PORT}/"; do sleep 5; done
TOKEN=$(curl -s -X POST "$ISSUER/oauth/v2/token" -d grant_type=client_credentials \
  -d client_id="$ZITADEL_CLIENT_ID" -d client_secret="$ZITADEL_CLIENT_SECRET" \
  -d scope="openid urn:zitadel:iam:org:project:id:$AUD_PROJECT:aud" | j 'print(d.get("access_token",""))')
code=$(curl -s -o /dev/null -w "%{http_code}" -H "Authorization: Bearer $TOKEN" \
  "http://localhost:${GW_HTTP_PORT}/$API_NAME/$API_VER/api/v1/auth/me")
[ "$code" = 200 ] && echo "OK: HTTP 200" || { echo "FAIL: HTTP $code"; exit 1; }