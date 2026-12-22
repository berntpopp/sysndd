#!/usr/bin/env bash
# Runs the inline shell commands of docker-compose.yml with stand-ins for Rscript
# and sleep, and checks the resolved settings that decide who can reach or
# impersonate whom. Needs `docker compose config`, not a Docker daemon.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# resolve <output-file> <compose-file> [NAME=value ...]
resolve() {
  local output="$1" file="$2"
  shift 2
  env -u TRAEFIK_TRUSTED_PROXY_CIDRS -u AUTH_ENDPOINT_TRUSTED_PROXY_CIDRS \
    -u CLUSTERING_SUBMIT_TRUSTED_PROXY_CIDRS -u ASYNC_JOB_STOP_GRACE_PERIOD "$@" \
    docker compose --env-file /dev/null -f "$ROOT/$file" config --format json \
    >"$output" 2>"$WORK/compose.err" || fail "$file does not resolve: $(cat "$WORK/compose.err")"
}

# query <json-file> <python expression over `services`>
query() {
  python3 -I -c '
import json, sys
services = json.load(open(sys.argv[1]))["services"]
print(eval(sys.argv[2]))
' "$1" "$2"
}

# The command as the container shell receives it: Compose keeps `$$` in its output.
container_command() {
  query "$WORK/base.json" "services['$1']['command'][2].replace('\$\$', '\$')"
}

resolve "$WORK/base.json" docker-compose.yml

# --- Worker drain ------------------------------------------------------------
# On SIGTERM the wrapper must keep the container alive until the R worker has
# finished its job, and must return the exit code of the worker.
mkdir "$WORK/bin"
cat >"$WORK/bin/Rscript" <<'STUB'
#!/usr/bin/env bash
if [ -n "${STUB_EXIT_NOW:-}" ]; then exit "$STUB_EXIT_NOW"; fi
echo started >"$STUB_DIR/started"
if [ -n "${STUB_STARTUP_SECONDS:-}" ]; then
  # The worker looks for the drain file only after it has loaded its code.
  sleep "$STUB_STARTUP_SECONDS"
  [ -e "$ASYNC_JOB_DRAIN_FILE" ] && exit 7
  exit 9
fi
while [ ! -e "$ASYNC_JOB_DRAIN_FILE" ]; do sleep 0.05; done
sleep 1
echo finished >"$STUB_DIR/finished"
exit 7
STUB
chmod +x "$WORK/bin/Rscript"

for service in worker worker-maintenance; do
  dir="$WORK/$service"
  mkdir "$dir"
  container_command "$service" >"$dir/command.sh"
  export STUB_DIR="$dir" ASYNC_JOB_DRAIN_FILE="$dir/drain"

  PATH="$WORK/bin:$PATH" bash "$dir/command.sh" &
  wrapper=$!
  for _ in $(seq 100); do [ -e "$dir/started" ] && break; sleep 0.05; done
  [ -e "$dir/started" ] || fail "$service: the worker did not start"
  kill -TERM "$wrapper"
  code=0
  wait "$wrapper" || code=$?
  [ -e "$dir/finished" ] || fail "$service: the wrapper exited before its worker finished"
  [ "$code" = 7 ] || fail "$service: exit code $code instead of the worker's 7"

  code=0
  STUB_EXIT_NOW=3 PATH="$WORK/bin:$PATH" bash "$dir/command.sh" || code=$?
  [ "$code" = 3 ] || fail "$service: a worker crash (3) was reported as $code"

  # A stop signal that arrives while R is still loading must not be lost.
  mkdir "$dir/early"
  STUB_DIR="$dir/early" STUB_STARTUP_SECONDS=1 PATH="$WORK/bin:$PATH" bash "$dir/command.sh" &
  wrapper=$!
  for _ in $(seq 100); do [ -e "$dir/early/started" ] && break; sleep 0.05; done
  kill -TERM "$wrapper"
  code=0
  wait "$wrapper" || code=$?
  [ "$code" = 7 ] || fail "$service: a stop signal during startup was lost (exit $code)"
done
! grep -Eq '(unlink|file\.remove)\(.*drain_file' "$ROOT/api/start_async_worker.R" ||
  fail "start_async_worker.R deletes the drain file, which may be a stop signal sent during startup"
unset STUB_DIR ASYNC_JOB_DRAIN_FILE

# --- Scheduler loops ---------------------------------------------------------
# An invalid time must stop the scheduler. Otherwise `sleep` fails at once and
# the loop runs its job continuously.
cat >"$WORK/bin/Rscript" <<'STUB'
#!/usr/bin/env bash
echo run >>"$STUB_DIR/runs"
STUB
cat >"$WORK/bin/sleep" <<'STUB'
#!/usr/bin/env bash
echo "$1" >>"$STUB_DIR/sleeps"
[ "$1" -gt 0 ] || exit 1
[ "$(wc -l <"$STUB_DIR/sleeps")" -lt 2 ] || kill -KILL "$PPID"
STUB
chmod +x "$WORK/bin/sleep"

# check_scheduler <service> <ok|refused> NAME=value ...
check_scheduler() {
  local service="$1" expected="$2" dir code=0
  shift 2
  dir="$(mktemp -d "$WORK/scheduler.XXXX")"
  container_command "$service" >"$dir/command.sh"
  env STUB_DIR="$dir" PATH="$WORK/bin:$PATH" "$@" timeout 10 bash "$dir/command.sh" \
    >"$dir/output" 2>&1 || code=$?
  if [ "$expected" = refused ]; then
    [ "$code" = 1 ] && [ ! -e "$dir/runs" ] || fail "$service accepted $* (exit $code)"
    grep -q FATAL "$dir/output" || fail "$service refused $* without a message"
  else
    [ -e "$dir/runs" ] || fail "$service did not run with $*: $(cat "$dir/output")"
    ! grep -Eq '^(-|0$)' "$dir/sleeps" || fail "$service did not sleep with $*"
  fi
}

for time in 24:30 4:5 noon ' '; do
  check_scheduler pubtatornidd-cron refused "PUBTATORNDD_NIGHTLY_AT=$time"
  check_scheduler ontology-mapping-cron refused "ONTOLOGY_MAPPING_REFRESH_AT=$time"
  check_scheduler log-cleanup refused "LOG_CLEANUP_AT=$time"
done
check_scheduler ontology-mapping-cron refused ONTOLOGY_MAPPING_REFRESH_DOW=7
check_scheduler pubtatornidd-cron ok PUBTATORNDD_NIGHTLY_AT=02:30
check_scheduler pubtatornidd-cron ok PUBTATORNDD_NIGHTLY_AT=2:30
check_scheduler ontology-mapping-cron ok ONTOLOGY_MAPPING_REFRESH_AT=23:59 ONTOLOGY_MAPPING_REFRESH_DOW=6
check_scheduler log-cleanup ok LOG_CLEANUP_AT=04:00

# --- Forwarded headers -------------------------------------------------------
trusted_ips() {
  query "$1" "[a.split('=', 1)[1] for a in services['traefik']['command'] if a.startswith('--entryPoints.web.forwardedHeaders.')]"
}
api_trust() {
  query "$1" "[services[s]['environment'][k] for s in ('api', 'api-enrichment') for k in ('AUTH_ENDPOINT_TRUSTED_PROXY_CIDRS', 'CLUSTERING_SUBMIT_TRUSTED_PROXY_CIDRS') if k in services[s]['environment']]"
}
[ "$(trusted_ips "$WORK/base.json")" = "['127.0.0.1/32']" ] ||
  fail "Traefik must trust no forwarded headers by default: $(trusted_ips "$WORK/base.json")"
[ "$(query "$WORK/base.json" "services['api']['environment']['AUTH_ENDPOINT_TRUSTED_PROXY_CIDRS']")" = "" ] ||
  fail "the API must trust no proxy by default"

resolve "$WORK/proxy.json" docker-compose.yml TRAEFIK_TRUSTED_PROXY_CIDRS=192.0.2.0/24,198.51.100.7/32
[ "$(trusted_ips "$WORK/proxy.json")" = "['192.0.2.0/24,198.51.100.7/32']" ] ||
  fail "TRAEFIK_TRUSTED_PROXY_CIDRS does not reach Traefik"
api_trust "$WORK/proxy.json" | grep -q "192.0.2.0/24" || fail "the API does not inherit the Traefik proxy list"
! api_trust "$WORK/proxy.json" | grep -q "''" || fail "an API throttle does not inherit the Traefik proxy list"

# --- Published ports and images ----------------------------------------------
resolve "$WORK/dev.json" docker-compose.dev.yml
exposed="$(query "$WORK/dev.json" "[(n, p.get('published')) for n, s in services.items() for p in s.get('ports', []) if p.get('host_ip') != '127.0.0.1']")"
[ "$exposed" = "[]" ] || fail "docker-compose.dev.yml publishes beyond localhost: $exposed"

unpinned="$(query "$WORK/base.json" "[s['image'] for s in services.values() if not s.get('build') and (':' not in s['image'].split('/')[-1] or s['image'].endswith(':latest'))]")"
[ "$unpinned" = "[]" ] || fail "docker-compose.yml uses images without a version: $unpinned"

echo "compose command tests passed"
