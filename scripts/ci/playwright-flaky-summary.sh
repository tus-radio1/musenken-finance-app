#!/usr/bin/env bash
# Report Playwright flaky tests (failed, then passed on retry) in the job
# summary. With `retries: 1` in CI such a test is green, so without this a new
# flake stays invisible until it fails twice in a row.
#
# Usage: playwright-flaky-summary.sh <playwright-json-report>
# Writes to $GITHUB_STEP_SUMMARY when set, otherwise to stdout. Never fails the
# job: it is a signal, not a gate.
set -euo pipefail

report="${1:?usage: playwright-flaky-summary.sh <playwright-json-report>}"
out="${GITHUB_STEP_SUMMARY:-/dev/stdout}"

if [ ! -f "$report" ]; then
  echo "::notice::No Playwright JSON report at $report; flaky count not available."
  exit 0
fi

# A truncated or malformed report must not turn the required check red.
if ! jq -e . "$report" >/dev/null 2>&1; then
  echo "::warning::Playwright JSON report unreadable; flaky count not available."
  exit 0
fi

flaky=$(jq '.stats.flaky // 0' "$report")
unexpected=$(jq '.stats.unexpected // 0' "$report")
expected=$(jq '.stats.expected // 0' "$report")
skipped=$(jq '.stats.skipped // 0' "$report")

{
  echo "### Playwright results"
  echo
  echo "| passed | flaky | failed | skipped |"
  echo "| ---: | ---: | ---: | ---: |"
  echo "| ${expected} | ${flaky} | ${unexpected} | ${skipped} |"
  if [ "$flaky" -gt 0 ]; then
    echo
    echo "Flaky tests (failed, then passed on retry):"
    echo
    jq -r '[.suites[]? | recurse(.suites[]?) | .specs[]?
            | select(any(.tests[]?; .status == "flaky"))
            | "- `\(.file)`: \(.title)"] | unique | .[]' "$report"
  fi
} >> "$out"

if [ "$flaky" -gt 0 ]; then
  echo "::warning::${flaky} flaky Playwright test(s) passed only on retry; see the job summary."
fi
