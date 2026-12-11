#!/usr/bin/env bash
# Guard the migration history of a pull request against its base branch.
#
# `supabase db push` rejects a local migration that sorts before the last one
# applied on the remote, and silently skips a version that is already applied.
# So a PR must only ADD migrations that sort after everything on the base, and
# must never modify, rename or delete one that already exists there.
#
# Usage: check-migrations.sh <base-ref>     e.g. origin/develop
# Run inside a clone with full history (fetch-depth: 0) at the PR head.
# Checks, each reported with the offending files:
#   1. added files are named <14-digit version>_<name>.sql
#   2. every added version is greater than the newest version on the base
#   3. no migration present on the base is modified, renamed, deleted or retyped
#   4. no version prefix is used twice in the PR head
# The base can still move after this runs (required checks are not strict), so
# this is a strong net, not a proof; re-check before merging if the base moved.
set -euo pipefail

base="${1:?usage: check-migrations.sh <base-ref>}"
MIGRATIONS_DIR="supabase/migrations"
NAME_PATTERN='^[0-9]{14}_.+\.sql$'

git rev-parse --verify --quiet "${base}^{commit}" >/dev/null \
  || { echo "::error::base ref '$base' not found (fetch full history)"; exit 1; }

errors=0
fail() { # fail <message>
  echo "::error::$1"
  errors=$((errors + 1))
}

version_of() { # version_of <path> -> leading digits before the first underscore
  local file
  file=$(basename "$1")
  echo "${file%%_*}"
}

# --no-renames: a rename is reported as delete + add, so it fails check 3.
added=$(git diff --no-renames --diff-filter=A --name-only "$base"...HEAD -- "$MIGRATIONS_DIR")
changed=$(git diff --no-renames --diff-filter=MDT --name-only "$base"...HEAD -- "$MIGRATIONS_DIR")

# Versions of the migration files in <ref>, one per line. Entries that do not
# match NAME_PATTERN (a README, a stray file) are not migrations and are ignored.
versions_in() { # versions_in <ref>
  local path
  git ls-tree --name-only "$1" "$MIGRATIONS_DIR/" | while read -r path; do
    if [[ $(basename "$path") =~ $NAME_PATTERN ]]; then
      version_of "$path"
    fi
  done
}

# Newest version on the base (empty when the base has no migrations yet).
base_latest=$(versions_in "$base" | sort | tail -n 1)

while read -r path; do
  [ -n "$path" ] || continue
  if ! [[ $(basename "$path") =~ $NAME_PATTERN ]]; then
    fail "$path: migration file name must match <14-digit version>_<name>.sql"
    continue
  fi
  version=$(version_of "$path")
  if [ -n "$base_latest" ] && ! [[ "$version" > "$base_latest" ]]; then
    fail "$path: version $version must sort after the newest migration on $base ($base_latest); re-timestamp it"
  fi
done <<<"$added"

while read -r path; do
  [ -n "$path" ] || continue
  fail "$path: already exists on $base and was modified, renamed or deleted; add a new migration instead"
done <<<"$changed"

duplicates=$(versions_in HEAD | sort | uniq -d)
while read -r version; do
  [ -n "$version" ] || continue
  fail "version $version is used by more than one migration file"
done <<<"$duplicates"

if [ "$errors" -ne 0 ]; then
  echo "migration check failed: $errors problem(s)"
  exit 1
fi
echo "migration check passed (newest on $base: ${base_latest:-none})"
