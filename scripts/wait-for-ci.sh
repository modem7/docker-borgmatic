#!/usr/bin/env sh
# Block until the GitHub Actions run for a commit has finished, and succeed only
# if every check passed. Used by .woodpecker.yml so an image is never published
# from a commit whose CI is failing or has not run.
#
#   wait-for-ci.sh <owner/repo> <commit-sha>
#
# Optional env: WORKFLOW (workflow name, default "Docker CI"), GITHUB_TOKEN (raises the API rate limit; not needed for a public
# repo), APPEAR_TIMEOUT (seconds to wait for checks to exist, default 600),
# RUN_TIMEOUT (seconds to wait for them to finish, default 2700), POLL (default 60; unauthenticated
# API calls are limited to 60 an hour per IP, so set GITHUB_TOKEN for long waits).
set -eu

repo=${1:?usage: wait-for-ci.sh owner/repo sha}
sha=${2:?usage: wait-for-ci.sh owner/repo sha}
appear_timeout=${APPEAR_TIMEOUT:-600}
run_timeout=${RUN_TIMEOUT:-2700}
poll=${POLL:-60}
max_errors=${MAX_API_ERRORS:-5}

workflow=${WORKFLOW:-Docker CI}
api="https://api.github.com/repos/${repo}/actions/runs?head_sha=${sha}&per_page=100"

fetch() {
  if [ -n "${GITHUB_TOKEN:-}" ]; then
    curl -fsS -H "Authorization: Bearer ${GITHUB_TOKEN}" -H "Accept: application/vnd.github+json" "$api"
  else
    curl -fsS -H "Accept: application/vnd.github+json" "$api"
  fi
}

start=$(date +%s)
errors=0
while :; do
  now=$(date +%s)
  elapsed=$((now - start))
  if ! body=$(fetch 2>/dev/null); then
    errors=$((errors + 1))
    if [ "$errors" -ge "$max_errors" ]; then
      echo "ERROR: GitHub API failed ${errors} times in a row (bad sha, rate limit or outage); refusing to publish."
      exit 1
    fi
    echo "GitHub API request failed (${errors}/${max_errors}), retrying..."
    sleep "$poll"
    continue
  fi
  errors=0
  # The newest run of the named workflow for this commit (a re-run supersedes).
  runs=$(printf '%s' "$body" | jq -c --arg w "$workflow" \
    '[.workflow_runs[] | select(.name == $w)] | sort_by(.created_at) | last // empty | [.]')
  total=$(printf '%s' "${runs:-[]}" | jq 'length')

  if [ "$total" -eq 0 ]; then
    if [ "$elapsed" -ge "$appear_timeout" ]; then
      echo "ERROR: no \"${workflow}\" run for ${sha} after ${appear_timeout}s; refusing to publish."
      exit 1
    fi
    echo "No \"${workflow}\" run yet for ${sha} (${elapsed}s)..."
    sleep "$poll"
    continue
  fi

  pending=$(printf '%s' "$runs" | jq '[.[] | select(.status != "completed")] | length')
  bad=$(printf '%s' "$runs" | jq -r '[.[] | select(.status == "completed" and .conclusion != "success") | "\(.name): \(.conclusion)"] | join(", ")')

  if [ -n "$bad" ]; then
    echo "ERROR: CI failed for ${sha}: ${bad}"
    exit 1
  fi
  if [ "$pending" -eq 0 ]; then
    echo "\"${workflow}\" passed for ${sha}."
    exit 0
  fi
  if [ "$elapsed" -ge "$run_timeout" ]; then
    echo "ERROR: CI for ${sha} still running after ${run_timeout}s; refusing to publish."
    exit 1
  fi
  echo "\"${workflow}\" still running (${elapsed}s)..."
  sleep "$poll"
done
