#!/usr/bin/env bash
# Starts the API for the tests that need a running one (sign-up and password reset
# with Mailpit, health, LLM and PubTator access), and waits until it answers.
#
#   MYSQL_DATABASE=sysndd_test MYSQL_USER=test MYSQL_PASSWORD=test \
#     scripts/ci-start-test-api.sh /tmp/test-api
#   ... run the tests with API_URL=http://127.0.0.1:7779 ...
#   kill "$(cat /tmp/test-api/pid)"
#
# The API runs from the given directory, which gets links to the checkout and its own
# config.yml. An existing api/config.yml is neither read nor changed. The database
# needs the schema (api/scripts/ci-load-test-schema.R).

set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
RUNTIME=${1:?usage: ci-start-test-api.sh <runtime directory>}
PORT=${TEST_API_PORT:-7779}
WAIT_SECONDS=${TEST_API_WAIT_SECONDS:-240}

mkdir -p "$RUNTIME"
RUNTIME=$(cd "$RUNTIME" && pwd)
mkdir -p "$RUNTIME/logs" "$RUNTIME/cache/external" "$RUNTIME/cache/network_layouts"
for entry in "$ROOT"/api/*; do
  case "${entry##*/}" in
    config.yml | logs | db | cache) ;;
    *) ln -sfn "$entry" "$RUNTIME/${entry##*/}" ;;
  esac
done
ln -sfn "$ROOT/db" "$RUNTIME/db"

# `secret` is the default of TEST_SECRET in api/tests/testthat/helper-db.R.
(umask 077 && cat >"$RUNTIME/config.yml") <<CONFIG
default:
  sysndd_db_local:
    workdir: "$RUNTIME"
    dbtype: mysql
    dbname: "${MYSQL_DATABASE:-sysndd_test}"
    user: "${MYSQL_USER:-test}"
    password: "${MYSQL_PASSWORD:-test}"
    salt: "test-salt"
    host: "${MYSQL_HOST:-127.0.0.1}"
    port: "${MYSQL_PORT:-3306}"
    port_self: "$PORT"
    secret: "${TEST_SECRET:-test-secret-for-ci}"
    refresh: 3600
    token_expiry: 3600
    base_url: "http://127.0.0.1"
    api_base_url: "http://127.0.0.1:$PORT"
    mail_noreply_user: "noreply@example.com"
    mail_noreply_host: "${SMTP_HOST:-127.0.0.1}"
    mail_noreply_port: ${SMTP_PORT:-1025}
    mail_noreply_use_ssl: FALSE
    mail_noreply_overwrite: TRUE
    omim_token: "ci"
CONFIG

if curl -s -o /dev/null --max-time 2 "http://127.0.0.1:$PORT/"; then
  echo "Port $PORT is already in use; the tests would talk to the wrong API" >&2
  exit 1
fi

# renv is active only inside api/, so pass on the libraries that it selects there.
R_LIBS=$(cd "$ROOT/api" && Rscript -e 'cat("\n", paste(.libPaths(), collapse = ":"), sep = "")' | tail -n 1)
export R_LIBS

# The account tests send more requests per minute than the limit allows by default.
cd "$RUNTIME"
ENVIRONMENT=local SMTP_PASSWORD="${SMTP_PASSWORD:-test}" AUTH_ENDPOINT_PER_CALLER_MAX=1000 \
  CACHE_DIR="$RUNTIME/cache" \
  EXTERNAL_PROXY_CACHE_DIR="$RUNTIME/cache/external" \
  NETWORK_LAYOUT_CACHE_DIR="$RUNTIME/cache/network_layouts" \
  nohup Rscript start_sysndd_api.R >"$RUNTIME/api.log" 2>&1 </dev/null &
pid=$!
echo "$pid" >"$RUNTIME/pid"

deadline=$((SECONDS + WAIT_SECONDS))
until curl -fsS -o /dev/null --max-time 5 "http://127.0.0.1:$PORT/api/health/" 2>/dev/null; do
  if ! kill -0 "$pid" 2>/dev/null; then
    echo "The API stopped during startup:" >&2
  elif [ "$SECONDS" -ge "$deadline" ]; then
    echo "The API did not answer within $WAIT_SECONDS seconds:" >&2
    kill "$pid"
  else
    sleep 2
    continue
  fi
  tail -n 60 "$RUNTIME/api.log" >&2
  exit 1
done
echo "API is ready on http://127.0.0.1:$PORT (pid $pid, log $RUNTIME/api.log)"
