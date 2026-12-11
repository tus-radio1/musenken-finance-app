#!/usr/bin/env bash
# Decide whether this run may deploy the DB although the branch may have moved.
#
# A run deploys when its commit is the branch tip. If the branch moved on, the
# run still deploys when the newer commits are strictly ahead of this one and
# change nothing under supabase/migrations/: deploying this commit then applies
# exactly what the tip would. That keeps a deploy from being dropped when the
# newer commit has no push CI run of its own (Dependabot auto-merge commits made
# by github-actions[bot], or `[skip ci]` commits). Otherwise the run stays out
# and the newer run is expected to deploy.
#
# Usage: deploy-tip-check.sh [--require]
#   default    write `deployable=true|false` to $GITHUB_OUTPUT, exit 0
#   --require  also exit 1 when not deployable (the deploy job's re-check, which
#              must fail rather than succeed as a no-op)
# Env (required): GITHUB_REPOSITORY, GITHUB_SHA, GITHUB_REF_NAME, GITHUB_OUTPUT,
#   GH_TOKEN. An API error exits non-zero and writes no `deployable=` line, so
#   the run never silently skips or deploys on an unknown state.
set -euo pipefail

: "${GITHUB_REPOSITORY:?}" "${GITHUB_SHA:?}" "${GITHUB_REF_NAME:?}" "${GITHUB_OUTPUT:?}"

require=false
case "${1:-}" in
  "") ;;
  --require) require=true ;;
  *) echo "usage: deploy-tip-check.sh [--require]" >&2; exit 1 ;;
esac

# Read by the jq filter below through `env`.
export MIGRATIONS_PREFIX="supabase/migrations/"
# The compare API lists at most 300 files; a full page may hide a migration.
COMPARE_FILES_LIMIT=300

finish() { # finish <true|false> <message>
  echo "deployable=$1" >>"$GITHUB_OUTPUT"
  if [ "$1" = true ]; then
    echo "$2"
  elif [ "$require" = true ]; then
    echo "::error::$2"
    exit 1
  else
    echo "::notice::$2"
  fi
  exit 0
}

tip=$(gh api "repos/$GITHUB_REPOSITORY/git/ref/heads/$GITHUB_REF_NAME" --jq .object.sha)
if [ "$tip" = "$GITHUB_SHA" ]; then
  finish true "$GITHUB_SHA is the tip of $GITHUB_REF_NAME"
fi

# "<status> <files> <migration files>"; renames count on both sides.
# shellcheck disable=SC2016 # `$files` is a jq variable, not a shell expansion
summary=$(gh api "repos/$GITHUB_REPOSITORY/compare/$GITHUB_SHA...$tip" --jq '
  (.files // []) as $files
  | "\(.status) \($files | length) \([$files[] | .filename, (.previous_filename // empty)
      | select(startswith(env.MIGRATIONS_PREFIX))] | length)"')
read -r status files migrations <<<"$summary"

if [ "$status" != "ahead" ]; then
  finish false "$GITHUB_SHA was superseded by $tip (compare status: $status); the newer run deploys."
fi
if [ "$files" -ge "$COMPARE_FILES_LIMIT" ]; then
  finish false "$GITHUB_SHA is behind $tip by $files or more files; cannot prove no migration changed, so the newer run deploys."
fi
if [ "$migrations" -ne 0 ]; then
  finish false "$GITHUB_SHA was superseded by $tip, which changes migrations; the newer run deploys."
fi
finish true "$GITHUB_SHA is behind $tip, but the newer commits change no migration; deploying this commit."
