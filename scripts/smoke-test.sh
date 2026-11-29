#!/usr/bin/env bash
# End-to-end smoke test of the real images: Postgres + migrate + collector + api + nginx.
# Used by CI after building the images; also runnable locally from the repo root:
#   ./scripts/smoke-test.sh
# Checks that the app works AND that key security controls hold.
set -euo pipefail

URL="http://127.0.0.1:8080"
fail() { echo "FAIL: $*"; docker compose logs --no-color --tail 40; exit 1; }
cleanup() { docker compose down -v --remove-orphans >/dev/null 2>&1 || true; }
trap cleanup EXIT

docker compose up -d --build --quiet-pull

echo "--- waiting for weather data (collector -> DB -> api -> nginx)"
for _ in $(seq 1 60); do
  # all locations have a current reading
  if curl -fs "$URL/api/weather/current" | jq -e 'length > 0 and all(.current != null)' >/dev/null 2>&1; then
    break
  fi
  sleep 2
done
curl -fs "$URL/api/weather/current" | jq -e 'length > 0 and all(.current != null)' >/dev/null \
  || fail "no current weather after 120s"
echo "ok   current weather for $(curl -fs "$URL/api/weather/current" | jq length) locations"

ID=$(curl -fs "$URL/api/weather/current" | jq '.[0].location.id')
POINTS=$(curl -fs "$URL/api/locations/$ID/history?hours=168" | jq '.observations | length')
[ "$POINTS" -gt 24 ] || fail "history backfill missing ($POINTS points)"
echo "ok   history: $POINTS points for the last 7 days"

check() { # check <expected-status> <method> <path> <description>
  code=$(curl -s -o /dev/null -w '%{http_code}' -X "$2" --path-as-is "$URL$3")
  [ "$code" = "$1" ] || fail "$4: expected $1, got $code"
  echo "ok   $4 ($code)"
}
check 200 GET  /                         "UI served"
check 422 GET  "/api/locations/$ID/history?hours=99999" "input validation"
check 404 GET  /metrics                  "internal endpoint not exposed"
check 404 GET  /api/docs                 "API docs disabled"
check 404 GET  /.env                     "unknown paths return 404"
check 403 POST /api/weather/current      "write methods blocked"

curl -sI "$URL/" | grep -qi '^content-security-policy:' || fail "CSP header missing"
echo "ok   security headers present"

echo "PASS: smoke test"
