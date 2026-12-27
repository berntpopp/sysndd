#!/usr/bin/env bash
# test-ci-summary.sh
#
# Simulates the result combinations that GitHub Actions can hand to
# scripts/ci-summary.sh, and checks that the script and ci.yml agree about which
# jobs exist and when they run. Needs bash, jq and python3.

set -u

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
REPO_ROOT=$(cd "$SCRIPT_DIR/../.." && pwd)
SUMMARY="$REPO_ROOT/scripts/ci-summary.sh"
WORKFLOW="$REPO_ROOT/.github/workflows/ci.yml"
JOBS="changes code-quality lint-api test-api-fast test-api-full check-app build-app make-doctor smoke-test"

PASS=0
FAIL=0

# needs_json <api app doctor smoke outputs> <default result> [job=result ...]
needs_json() {
  local outputs="$1" default="$2" job json
  shift 2
  read -r api app doctor smoke <<<"$outputs"
  json=$(jq -n --arg r "$default" --arg jobs "$JOBS" \
    --arg api "$api" --arg app "$app" --arg doctor "$doctor" --arg smoke "$smoke" '
      ($jobs | split(" ") | map({key: ., value: {result: $r, outputs: {}}}) | from_entries)
      | .changes.outputs = {api: $api, app: $app, doctor: $doctor, smoke: $smoke}')
  for job in "$@"; do
    json=$(jq --arg j "${job%%=*}" --arg r "${job#*=}" '.[$j].result = $r' <<<"$json")
  done
  printf '%s' "$json"
}

# expect <pass|fail> <description> <event> <outputs> <default> [job=result ...]
expect() {
  local want="$1" message="$2" event="$3" got=pass
  shift 3
  NEEDS_JSON=$(needs_json "$@") EVENT_NAME="$event" bash "$SUMMARY" >/dev/null 2>&1 || got=fail
  if [ "$got" = "$want" ]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf '  FAIL  %s (expected %s, got %s)\n' "$message" "$want" "$got"
  fi
}

ALL="true true true true"
NONE="false false false false"

# Green runs
expect pass "PR, everything changed" pull_request "$ALL" success test-api-full=skipped
expect pass "PR, no filter matched" pull_request "$NONE" skipped changes=success code-quality=success
expect pass "PR, frontend only" pull_request "false true false false" skipped \
  changes=success code-quality=success check-app=success build-app=success
expect pass "PR, database only" pull_request "true false false true" skipped \
  changes=success code-quality=success lint-api=success test-api-fast=success smoke-test=success
expect pass "push, no filter matched" push "$NONE" skipped changes=success code-quality=success \
  test-api-full=success make-doctor=success smoke-test=success
expect pass "nightly, no filter matched" schedule "$NONE" skipped changes=success code-quality=success \
  test-api-full=success make-doctor=success smoke-test=success

# A failed first job makes GitHub skip everything that needs it.
expect fail "changes failed, the rest skipped" pull_request "   " skipped changes=failure
expect fail "changes failed after the filter ran" pull_request "$ALL" skipped changes=failure code-quality=success
expect fail "audit failed" pull_request "$NONE" skipped changes=success code-quality=failure
expect fail "changes was cancelled" pull_request "$ALL" skipped changes=cancelled code-quality=success
expect fail "path filter gave no output" pull_request "   " skipped changes=success code-quality=success

# Every job: no result except success (or a justified skip) may pass.
for result in failure cancelled missing; do
  for job in $JOBS; do
    expect fail "PR, $job $result" pull_request "$ALL" success test-api-full=skipped "$job=$result"
    expect fail "push, $job $result" push "$ALL" success test-api-fast=skipped "$job=$result"
    expect fail "PR without matches, $job $result" pull_request "$NONE" skipped \
      changes=success code-quality=success "$job=$result"
  done
done
for job in changes code-quality lint-api test-api-fast check-app build-app make-doctor smoke-test; do
  expect fail "PR, needed job $job skipped" pull_request "$ALL" success test-api-full=skipped "$job=skipped"
done
for job in changes code-quality lint-api test-api-full check-app build-app make-doctor smoke-test; do
  expect fail "push, needed job $job skipped" push "$ALL" success test-api-fast=skipped "$job=skipped"
done
for job in test-api-full make-doctor smoke-test; do
  expect fail "push without matches, $job skipped" push "$NONE" success \
    lint-api=skipped test-api-fast=skipped check-app=skipped build-app=skipped "$job=skipped"
done

# ci.yml must describe the same jobs and conditions.
if python3 - "$WORKFLOW" "$JOBS" <<'PY'
import re, sys

# The runner's Python may not have a YAML module. Read the job blocks by indent.
text = open(sys.argv[1], encoding="utf-8").read().split("\njobs:\n", 1)[1]
names = sys.argv[2].split()
parts = re.split(r"^  ([a-z][a-z0-9-]*):\n", text, flags=re.M)
jobs = dict(zip(parts[1::2], parts[2::2]))

def key(job, name):
    found = re.search(rf"^    {name}:[ ]*(.*(?:\n      .*)*)", jobs[job], flags=re.M)
    return found.group(1) if found else ""

problems = []
needs = re.findall(r"[a-z][a-z0-9-]*", key("ci-success", "needs"))
if sorted(needs) != sorted(names):
    problems.append("ci-success needs differ from the summary job list")

API, APP = "needs.changes.outputs.api=='true'", "needs.changes.outputs.app=='true'"
expected = {
    "changes": "", "code-quality": "", "lint-api": API, "check-app": APP, "build-app": APP,
    "test-api-fast": "github.event_name=='pull_request'&&" + API,
    "test-api-full": "github.event_name!='pull_request'",
    "make-doctor": "github.event_name!='pull_request'||needs.changes.outputs.doctor=='true'",
    "smoke-test": "github.event_name!='pull_request'||needs.changes.outputs.smoke=='true'",
}
for name in names:
    condition = re.sub(r"\$\{\{|\}\}|\s", "", key(name, "if"))
    if condition != expected[name]:
        problems.append(f"{name}: condition changed to {condition!r}, update ci-summary.sh")
if key("code-quality", "needs"):
    problems.append("code-quality must not depend on another job")
if "code-quality-audit" in jobs["changes"]:
    problems.append("the audit must not run in the job that all others need")
print("\n".join("  FAIL  " + p for p in problems))
sys.exit(bool(problems))
PY
then
  PASS=$((PASS + 1))
else
  FAIL=$((FAIL + 1))
fi

if [ "$FAIL" -eq 0 ]; then
  printf 'All ci-summary tests passed (%d assertions).\n' "$PASS"
  exit 0
fi
printf 'ci-summary tests failed: %d of %d\n' "$FAIL" "$((PASS + FAIL))"
exit 1
