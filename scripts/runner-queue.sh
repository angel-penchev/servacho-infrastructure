#!/usr/bin/env bash
# Fails if a job for a self-hosted runner waits too long while no other job
# uses that runner. Needs gh, jq, GITHUB_REPOSITORY and a token that can read
# Actions.
set -euo pipefail

max_minutes=${MAX_MINUTES:-20}
api="repos/$GITHUB_REPOSITORY/actions"

jobs_of() {
  local run
  gh api --paginate "$api/runs?status=$1&per_page=100" --jq '.workflow_runs[].id' |
    while read -r run; do
      gh api --paginate "$api/runs/$run/jobs?per_page=100" --jq '.jobs[]
        | select(.labels | index("self-hosted"))
        | {name, status, created_at, html_url}'
    done
}

# A run with one active job and one waiting job has the status in_progress.
jobs=$({ jobs_of queued; jobs_of in_progress; } | jq -s .)

if jq -e 'any(.[]; .status == "in_progress")' <<<"$jobs" >/dev/null; then
  echo "A job uses the self-hosted runner. Other jobs can wait for it."
  exit 0
fi

stuck=$(jq -r --argjson max "$max_minutes" '.[]
  | select(.status == "queued")
  | ((now - (.created_at | fromdateiso8601)) / 60 | floor) as $age
  | select($age >= $max)
  | "::error::\(.name) waits for a self-hosted runner for \($age) minutes: \(.html_url)"' <<<"$jobs")

if [[ -n "$stuck" ]]; then
  echo "$stuck"
  echo "See docs/management-plane-nixos.md, \"Activation and recovery\"."
  exit 1
fi
echo "No job waits longer than $max_minutes minutes."
