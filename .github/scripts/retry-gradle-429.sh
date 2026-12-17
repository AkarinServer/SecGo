#!/usr/bin/env bash
# Flutter's immediate Gradle retry can hit the same Maven rate limit.
set -euo pipefail

log=$(mktemp)
trap 'rm -f "$log"' EXIT

for delay in 60 120 0; do
  if "$@" 2>&1 | tee "$log"; then
    exit 0
  else
    status=$?
  fi

  if (( delay == 0 )) || ! grep -Eq 'Could not (GET|HEAD) .*Received status code 429 from server' "$log"; then
    exit "$status"
  fi

  echo "::warning::Gradle dependency download rate limited (HTTP 429). Retrying in ${delay}s."
  sleep "$delay"
done
