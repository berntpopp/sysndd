#!/usr/bin/env bash
# test-ci-smoke.sh
#
# Bash harness for scripts/ci-smoke.sh.
#
# This test stubs make/docker/curl so it can verify the script's control flow
# without building containers. The pinned regression is that the script must
# retry the SPA header probe until it gets a real 200 response instead of
# failing immediately on a transient 404/empty response while the frontend
# router is still starting up. A service that stops or restarts after the health
# check must fail the run.

set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
SMOKE_SCRIPT="$REPO_ROOT/scripts/ci-smoke.sh"

PASS=0
FAIL=0

assert_equal() {
  local expected="$1"
  local actual="$2"
  local message="$3"
  if [ "$expected" = "$actual" ]; then
    PASS=$((PASS + 1))
    printf '  \033[32mPASS\033[0m  %s\n' "$message"
  else
    FAIL=$((FAIL + 1))
    printf '  \033[31mFAIL\033[0m  %s (expected=%s actual=%s)\n' "$message" "$expected" "$actual"
  fi
}

# run_smoke <worker state after the wait>
# The fake docker reports a stable api and a worker with the given state.
run_smoke() {
  local worker_after="$1"
  local dir
  local fakebin
  local state
  local exit_code
  dir=$(mktemp -d)
  fakebin="$dir/fakebin"
  state="$dir/state"
  mkdir -p "$fakebin" "$state/api"

  cp "$REPO_ROOT/.env.example" "$state/.env"
  cp "$REPO_ROOT/api/config.yml.example" "$state/api/config.yml"

  cat > "$fakebin/make" <<'EOF'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" > "${TEST_STATE_DIR:?}/make_called"
exit 99
EOF

  cat > "$fakebin/docker" <<'EOF'
#!/usr/bin/env bash
set -eu
printf '%s\n' "$*" >> "${TEST_STATE_DIR:?}/docker_calls"
case "$*" in
  *"config --services") printf 'api\nworker\n' ;;
  *"ps -aq") printf 'id-1-api\nid-2-api\nid-worker\n' ;;
  *"exec -T mysql-cron-backup /backup.sh") exit "${TEST_BACKUP_EXIT:-0}" ;;
  inspect*id-1-api) echo "api running 1" ;;
  inspect*id-2-api) echo "${TEST_SECOND_API:-api running 0}" ;;
  inspect*id-worker)
    if [ -f "$TEST_STATE_DIR/slept" ] || [ -n "${TEST_WORKER_ALWAYS:-}" ]; then
      echo "$TEST_WORKER_AFTER"
    else
      echo "worker running 0"
    fi
    ;;
esac
exit 0
EOF

  cat > "$fakebin/sleep" <<'EOF'
#!/usr/bin/env bash
if [ "$1" = "77" ]; then touch "${TEST_STATE_DIR:?}/slept"; fi
exit 0
EOF

  cat > "$fakebin/curl" <<'EOF'
#!/usr/bin/env bash
set -eu
state_dir="${TEST_STATE_DIR:?}"
url="${@: -1}"

if [[ "$url" == *"/api/health/ready" ]]; then
  count_file="$state_dir/health_count"
  count=0
  if [ -f "$count_file" ]; then
    count=$(cat "$count_file")
  fi
  count=$((count + 1))
  printf '%s' "$count" > "$count_file"
  if [ "$count" -lt 2 ]; then
    exit 22
  fi
  printf 'ok\n'
  exit 0
fi

if [[ "$url" == *"http://localhost/"* ]]; then
  count_file="$state_dir/spa_count"
  count=0
  if [ -f "$count_file" ]; then
    count=$(cat "$count_file")
  fi
  count=$((count + 1))
  printf '%s' "$count" > "$count_file"
  if [ "$count" -lt 3 ]; then
    printf 'HTTP/1.1 404 Not Found\r\nX-Content-Type-Options: nosniff\r\n\r\n'
    exit 0
  fi
  cat <<'HEADERS'
HTTP/1.1 200 OK
Strict-Transport-Security: max-age=63072000; includeSubDomains; preload
X-Content-Type-Options: nosniff
X-Frame-Options: SAMEORIGIN
Referrer-Policy: strict-origin-when-cross-origin
Permissions-Policy: geolocation=()
Content-Security-Policy: default-src 'none'
Server: nginx

HEADERS
  exit 0
fi

exit 0
EOF

  chmod +x "$fakebin/make" "$fakebin/docker" "$fakebin/sleep" "$fakebin/curl"

  (
    cd "$state" || exit 1
    PATH="$fakebin:$PATH" \
      TEST_STATE_DIR="$state" \
      TEST_WORKER_AFTER="$worker_after" \
      SMOKE_SETTLE_SECONDS=77 \
      SMOKE_RETRIES=2 \
      SMOKE_RETRY_SLEEP_SECONDS=0 \
      SMOKE_SPA_RETRIES=4 \
      SMOKE_SPA_RETRY_SLEEP_SECONDS=0 \
      bash "$SMOKE_SCRIPT" >/dev/null 2>&1
  )
  exit_code=$?

  SMOKE_EXIT="$exit_code"
  SMOKE_STATE="$state"
  SMOKE_DIR="$dir"
}

case_spa_probe_retries_until_headers_ready() {
  run_smoke "worker running 0"
  local state="$SMOKE_STATE"
  assert_equal 0 "$SMOKE_EXIT" "ci-smoke succeeds once SPA returns 200 with headers"
  assert_equal 3 "$(cat "$state/spa_count")" "ci-smoke retries SPA probe until the third attempt"
  assert_equal "absent" "$([ -f "$state/make_called" ] && printf present || printf absent)" "ci-smoke does not call make preflight"
  assert_equal 1 "$(grep -c '^compose -f docker-compose.yml up -d$' "$state/docker_calls")" "ci-smoke starts compose once"
  assert_equal 0 "$(grep -c -- '--build' "$state/docker_calls" || true)" "ci-smoke does not force compose rebuilds"
  assert_equal 1 "$(grep -c '^compose -f docker-compose.yml down$' "$state/docker_calls")" "ci-smoke tears compose down"

  rm -rf "$SMOKE_DIR"
}

case_unstable_service_fails() {
  local state
  for state in "worker restarting 3" "worker running 1" "worker exited 0" ""; do
    run_smoke "$state"
    assert_equal 4 "$SMOKE_EXIT" "ci-smoke fails when the worker state becomes '${state:-missing}'"
    assert_equal 1 "$(grep -c '^compose -f docker-compose.yml down$' "$SMOKE_STATE/docker_calls")" \
      "ci-smoke tears compose down after '${state:-missing}'"
    rm -rf "$SMOKE_DIR"
  done
}

case_states_that_never_change_fail() {
  # Nothing differs between the two looks, so only the state itself tells.
  TEST_SECOND_API="api exited 0" run_smoke "worker running 0"
  assert_equal 4 "$SMOKE_EXIT" "ci-smoke fails when one of two api containers is down"
  rm -rf "$SMOKE_DIR"
  TEST_WORKER_ALWAYS=1 run_smoke ""
  assert_equal 4 "$SMOKE_EXIT" "ci-smoke fails when a service never had a container"
  rm -rf "$SMOKE_DIR"
}

case_failing_backup_fails() {
  TEST_BACKUP_EXIT=1 run_smoke "worker running 0"
  assert_equal 5 "$SMOKE_EXIT" "ci-smoke fails when no backup can be written"
  assert_equal 1 "$(grep -c '^compose -f docker-compose.yml down$' "$SMOKE_STATE/docker_calls")" \
    "ci-smoke tears compose down after the failed backup"
  rm -rf "$SMOKE_DIR"
}

printf 'Running ci-smoke harness tests\n\n'
case_spa_probe_retries_until_headers_ready
case_unstable_service_fails
case_states_that_never_change_fail
case_failing_backup_fails

printf '\n'
if [ "$FAIL" -eq 0 ]; then
  printf '\033[32mAll ci-smoke harness tests passed (%d assertions).\033[0m\n' "$PASS"
  exit 0
fi

printf '\033[31mci-smoke harness failed: %d assertion(s) failed.\033[0m\n' "$FAIL"
exit 1
