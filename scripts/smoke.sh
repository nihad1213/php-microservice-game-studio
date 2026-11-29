#!/usr/bin/env bash
# Checks an already running stack: every service answers and the gateway routes work.
# Usage: ./scripts/smoke.sh        (stack must be up and migrated)
set -uo pipefail

GATEWAY="${GATEWAY:-http://localhost:8080}"
failed=0

check() {   # check <name> <url> [expected status]
  local name="$1" url="$2" expected="${3:-200}" code="000"
  for _ in $(seq 1 15); do
    code=$(curl -s -o /dev/null -w '%{http_code}' "$url" || true)
    if [ "$code" = "$expected" ]; then
      echo "ok    $name ($code)"
      return 0
    fi
    sleep 2
  done
  echo "FAIL  $name: expected $expected, got $code ($url)"
  failed=1
}

check "developer-service /health"  http://localhost:8001/health
check "team-service /health"       http://localhost:8002/health
check "game-service /health"       http://localhost:8003/health
check "sales-service /health"      http://localhost:8004/health

check "gateway -> developers"      "$GATEWAY/api/v1/developers"
check "gateway -> teams"           "$GATEWAY/api/v1/teams"
check "gateway -> games"           "$GATEWAY/api/v1/games"
check "gateway -> sales"           "$GATEWAY/api/v1/sales"
check "gateway -> sales report"    "$GATEWAY/api/v1/sales/reports/by-game"

check "unknown developer is a 404" "$GATEWAY/api/v1/developers/99999" 404

if [ "$failed" -ne 0 ]; then
  echo "Smoke check failed."
  exit 1
fi
echo "Smoke check passed."
