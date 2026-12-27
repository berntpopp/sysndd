#!/usr/bin/env bash
# ci-summary.sh
#
# Decides whether the "CI Success" check of .github/workflows/ci.yml is green.
#
# A job that GitHub skipped says nothing about the change: it is also skipped
# when the job it needs has failed. A skipped job is therefore accepted only when
# the event and the path filters say that the job was not needed.
#
# Input (environment):
#   NEEDS_JSON  toJSON(needs) of the summary job
#   EVENT_NAME  github.event_name
#
# Keep required_jobs() in step with the `if:` conditions in ci.yml.
# scripts/tests/test-ci-summary.sh checks the job list and the conditions.

set -euo pipefail

: "${NEEDS_JSON:?NEEDS_JSON is required}"
: "${EVENT_NAME:?EVENT_NAME is required}"

ALL_JOBS="changes code-quality lint-api test-api-fast test-api-full check-app build-app make-doctor smoke-test"

job_result() { jq -r --arg job "$1" '.[$job].result // "missing"' <<<"$NEEDS_JSON"; }
filter_output() { jq -r --arg name "$1" '.changes.outputs[$name] // "missing"' <<<"$NEEDS_JSON"; }

failed=0
reject() {
  echo "::error::$1"
  failed=1
}

for name in api app doctor smoke; do
  value=$(filter_output "$name")
  case "$value" in
    true | false) ;;
    *) reject "path filter '$name' has no usable output ($value)" ;;
  esac
done

required_jobs() {
  local pull_request=false
  [ "$EVENT_NAME" = "pull_request" ] && pull_request=true

  echo changes
  echo code-quality
  if [ "$(filter_output api)" = "true" ]; then
    echo lint-api
    [ "$pull_request" = "true" ] && echo test-api-fast
  fi
  if [ "$(filter_output app)" = "true" ]; then
    echo check-app
    echo build-app
  fi
  [ "$pull_request" = "true" ] || echo test-api-full
  if [ "$pull_request" = "false" ] || [ "$(filter_output doctor)" = "true" ]; then
    echo make-doctor
  fi
  if [ "$pull_request" = "false" ] || [ "$(filter_output smoke)" = "true" ]; then
    echo smoke-test
  fi
}
required=" $(required_jobs | tr '\n' ' ')"

for job in $ALL_JOBS; do
  result=$(job_result "$job")
  echo "$job: $result"
  if [ "$result" = "success" ]; then
    continue
  fi
  if [[ "$required" == *" $job "* ]]; then
    reject "required job '$job' did not succeed ($result)"
  elif [ "$result" != "skipped" ]; then
    reject "job '$job' did not succeed ($result)"
  fi
done

if [ "$failed" -ne 0 ]; then
  echo "One or more required CI jobs did not succeed"
  exit 1
fi
echo "All required CI jobs passed"
