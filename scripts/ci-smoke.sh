#!/usr/bin/env bash
# ci-smoke.sh
#
# CI smoke test: bring the production stack up once and curl
# /api/health/ready until it returns 200. Used by the `smoke-test` job in
# .github/workflows/ci.yml and also runnable locally:
#
#   ./scripts/ci-smoke.sh
#
# CI prebuilds the API image with Docker Buildx cache and passes
# SYSNDD_API_IMAGE=sysndd-api:preflight so compose can reuse that local image
# for both api and worker. The app image is still built by compose. The script
# fails loudly with context (docker ps / docker logs) so CI logs are
# immediately actionable.
#
# Exit codes:
#   0 — health endpoint responded 200
#   1 — compose startup failed
#   2 — health endpoint never returned 200 after retries
#   3 — SPA header assertion failed
#   4 — a service is not running or keeps restarting

set -eu

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/.." && pwd)

log() { printf '[ci-smoke] %s\n' "$*"; }
fail() { printf '[ci-smoke] FAIL: %s\n' "$*" >&2; }

# Seed gitignored runtime files from committed templates if missing. The API
# image no longer bakes api/config.yml into image layers; this seed exists so
# docker compose can satisfy the runtime /app/config.yml bind mount on fresh CI
# checkouts and local smoke runs.
seed_from_template() {
  # seed_from_template <target> <template>
  local target="$1"
  local template="$2"
  if [ -f "$target" ]; then
    return 0
  fi
  if [ ! -f "$template" ]; then
    fail "neither $target nor its template $template exists"
    return 1
  fi
  log "seeding $target from $template (missing on this checkout)"
  cp "$template" "$target"
}

seed_from_template "$REPO_ROOT/api/config.yml" "$REPO_ROOT/api/config.yml.example"
seed_from_template "$REPO_ROOT/.env"           "$REPO_ROOT/.env.example"

HEALTH_URL="${SMOKE_HEALTH_URL:-http://localhost/api/health/ready}"
# Traefik Host header. The prod docker-compose.yml routes by Host(...) ONLY
# on the real hostname — without this header curl hits traefik but gets a
# 404 because no router matches. See the preflight block in the Makefile
# for the matching config. Override with SMOKE_HOST_HEADER=... if you
# re-point HEALTH_URL at a different stack.
HEALTH_HOST_HEADER="${SMOKE_HOST_HEADER:-sysndd.dbmr.unibe.ch}"
# Total retries = RETRIES, sleep = RETRY_SLEEP_SECONDS.
RETRIES="${SMOKE_RETRIES:-30}"
RETRY_SLEEP_SECONDS="${SMOKE_RETRY_SLEEP_SECONDS:-2}"
SPA_RETRIES="${SMOKE_SPA_RETRIES:-30}"
SPA_RETRY_SLEEP_SECONDS="${SMOKE_SPA_RETRY_SLEEP_SECONDS:-2}"
SETTLE_SECONDS="${SMOKE_SETTLE_SECONDS:-20}"

dump_context() {
  fail "dumping diagnostic context"
  (cd "$REPO_ROOT" && docker ps -a || true) >&2
  (cd "$REPO_ROOT" && docker compose -f docker-compose.yml logs --tail=80 api || true) >&2
}

log "step 1/5: start prod stack"
if ! (cd "$REPO_ROOT" && docker compose -f docker-compose.yml up -d); then
  dump_context
  exit 1
fi
trap '(cd "$REPO_ROOT" && docker compose -f docker-compose.yml down) || true' EXIT

log "step 2/5: curl -f -H 'Host: $HEALTH_HOST_HEADER' $HEALTH_URL (retries=$RETRIES, sleep=${RETRY_SLEEP_SECONDS}s)"
i=0
health_ok=0
while [ "$i" -lt "$RETRIES" ]; do
  if curl -fsS -H "Host: $HEALTH_HOST_HEADER" "$HEALTH_URL" >/dev/null 2>&1; then
    log "health endpoint OK on attempt $((i + 1))"
    health_ok=1
    break
  fi
  i=$((i + 1))
  sleep "$RETRY_SLEEP_SECONDS"
done

if [ "$health_ok" -ne 1 ]; then
  fail "health endpoint did not return 200 after $RETRIES attempts"
  dump_context
  exit 2
fi

# Step 3: assert the SPA root emits the security headers declared in
# app/docker/nginx/security-headers.conf. Guards against two regression
# classes:
#   1. A new location{} block in local.conf forgetting the
#      `include /etc/nginx/security-headers.conf;` line (nginx's add_header
#      inheritance would silently drop the headers — this is exactly what
#      #296 was).
#   2. `server_tokens off` being reverted, leaking the nginx version.
log "step 3/5: assert SPA security headers"
SPA_URL="${SMOKE_SPA_URL:-http://localhost/}"
SPA_HEADERS=""
i=0
while [ "$i" -lt "$SPA_RETRIES" ]; do
  SPA_HEADERS=$(curl -fsSI -H "Host: $HEALTH_HOST_HEADER" "$SPA_URL" 2>/dev/null || true)
  if printf '%s' "$SPA_HEADERS" | grep -Eq '^HTTP/[0-9.]+ 200'; then
    break
  fi
  i=$((i + 1))
  sleep "$SPA_RETRY_SLEEP_SECONDS"
done

if ! printf '%s' "$SPA_HEADERS" | grep -Eq '^HTTP/[0-9.]+ 200'; then
  fail "could not fetch 200 headers from $SPA_URL after $SPA_RETRIES attempts"
  if [ -n "$SPA_HEADERS" ]; then
    printf '%s\n' "$SPA_HEADERS" >&2
  fi
  dump_context
  exit 3
fi

missing=0
for h in \
    "Strict-Transport-Security" \
    "X-Content-Type-Options" \
    "X-Frame-Options" \
    "Referrer-Policy" \
    "Permissions-Policy" \
    "Content-Security-Policy"; do
  if ! printf '%s' "$SPA_HEADERS" | grep -iq "^${h}:"; then
    fail "missing security header on $SPA_URL: $h"
    missing=1
  fi
done

# server_tokens off → Server: nginx (no /version). A leak like `Server: nginx/1.30.0`
# means server_tokens has regressed.
if printf '%s' "$SPA_HEADERS" | grep -Eiq "^server:[[:space:]]*nginx/[0-9]"; then
  fail "Server header leaks nginx version — server_tokens off regressed"
  missing=1
fi

if [ "$missing" -ne 0 ]; then
  fail "security-header assertion failed. Received headers:"
  printf '%s\n' "$SPA_HEADERS" >&2
  dump_context
  exit 3
fi

log "all security headers present, nginx version not leaked"

# Step 4: the workers, the enrichment lane and the cron containers have no route
# that the steps above would notice. All services restart on failure, so a crash
# loop shows as a growing restart count and not only as a stopped container.
log "step 4/5: assert that every service stays up for ${SETTLE_SECONDS}s"

service_states() {
  # One "<service> <status> <restart count>" line per container.
  (
    cd "$REPO_ROOT"
    for id in $(docker compose -f docker-compose.yml ps -aq); do
      docker inspect --format \
        '{{index .Config.Labels "com.docker.compose.service"}} {{.State.Status}} {{.RestartCount}}' "$id"
    done
  ) | sort
}

SERVICES=$(cd "$REPO_ROOT" && docker compose -f docker-compose.yml config --services)
STATES_BEFORE=$(service_states)
sleep "$SETTLE_SECONDS"
STATES_AFTER=$(service_states)

if [ -z "$SERVICES" ]; then
  fail "docker compose lists no services"
  exit 4
fi
unstable=0
for service in $SERVICES; do
  before=$(printf '%s\n' "$STATES_BEFORE" | grep "^$service " || true)
  after=$(printf '%s\n' "$STATES_AFTER" | grep "^$service " || true)
  # A service can have several containers (the api has two), one per line.
  not_running=$(printf '%s\n' "$after" | grep -v "^$service running " || true)
  if [ -z "$after" ] || [ -n "$not_running" ] || [ "$before" != "$after" ]; then
    fail "service $service is not stable: before='${before:-missing}' after='${after:-missing}'"
    (cd "$REPO_ROOT" && docker compose -f docker-compose.yml logs --tail=40 "$service" || true) >&2
    unstable=1
  fi
done

if [ "$unstable" -ne 0 ]; then
  dump_context
  exit 4
fi

log "all services are running and none restarted"

# Step 5: a backup container that cannot log in keeps running and looks healthy.
log "step 5/5: write a database backup"
if ! (cd "$REPO_ROOT" && docker compose -f docker-compose.yml exec -T mysql-cron-backup /backup.sh); then
  fail "the backup container could not dump the database"
  (cd "$REPO_ROOT" && docker compose -f docker-compose.yml logs --tail=40 mysql-cron-backup || true) >&2
  dump_context
  exit 5
fi
exit 0

# NOTE (#535): a runtime 404 check for /stats.html and /assets/*.map against the
# prod stack was intentionally deferred — the smoke harness meta-test
# (scripts/tests/test-ci-smoke.sh) mocks curl to 200 for all paths and asserts a
# fixed probe-call count, so adding curls here needs the harness updated in the
# same change. The nginx deny (local.conf) + the CI dist-artifact assertion +
# the build verification already cover the regression; wire the HTTP 404 probe
# in with a harness update as a follow-up.
