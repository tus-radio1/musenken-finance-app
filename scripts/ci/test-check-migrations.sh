#!/usr/bin/env bash
# Harness for scripts/ci/check-migrations.sh.
#
# Builds a throwaway repo whose `develop` branch holds a copy of the real
# supabase/migrations files, then branches a "PR" off it for each scenario.
# Nothing is written outside a temp directory.
#
# Usage: scripts/ci/test-check-migrations.sh
# Exits non-zero when any case fails.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/scripts/ci/check-migrations.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
REPO="$WORK/repo"
MIGRATIONS="supabase/migrations"

git init -q -b develop "$REPO"
git -C "$REPO" config user.email test@example.com
git -C "$REPO" config user.name test
git -C "$REPO" config core.autocrlf false
mkdir -p "$REPO/$MIGRATIONS"
cp "$ROOT/$MIGRATIONS"/*.sql "$REPO/$MIGRATIONS/"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "develop"

latest_file=$(find "$REPO/$MIGRATIONS" -name '*.sql' | sort | tail -n 1)
latest_version=$(basename "$latest_file")
latest_version="${latest_version%%_*}"
first_file=$(find "$REPO/$MIGRATIONS" -name '*.sql' | sort | head -n 1)

failures=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; failures=$((failures + 1)); }

# scenario <name> <expect: pass|fail> <setup command string run inside $REPO>
scenario() {
  local name=$1 expect=$2 setup=$3 rc out
  git -C "$REPO" checkout -q -B pr develop
  (cd "$REPO" && eval "$setup")
  git -C "$REPO" add -A
  git -C "$REPO" commit -q --allow-empty -m "pr"
  set +e
  out=$(cd "$REPO" && "$SCRIPT" develop 2>&1)
  rc=$?
  set -e
  if [ "$expect" = pass ] && [ "$rc" -eq 0 ]; then
    pass "$name"
  elif [ "$expect" = fail ] && [ "$rc" -ne 0 ]; then
    pass "$name"
    echo "$out" | grep '^::error::' | sed 's/^/        /'
  else
    fail "$name (exit $rc)"
    echo "        ${out//$'\n'/$'\n        '}"
  fi
}

after="$((latest_version + 1))"
before="$((latest_version - 1))"

scenario "(a) current migrations, no PR change" pass ":"
scenario "(a) new migration after the latest" pass \
  "echo 'select 1;' > $MIGRATIONS/${after}_new.sql"
scenario "(b) new migration before the latest" fail \
  "echo 'select 1;' > $MIGRATIONS/${before}_late.sql"
scenario "(b) new migration with the latest version" fail \
  "echo 'select 1;' > $MIGRATIONS/${latest_version}_same.sql"
scenario "(b) new migration with a very old timestamp" fail \
  "echo 'select 1;' > $MIGRATIONS/20200101000000_old.sql"
scenario "(c) merged migration modified" fail \
  "echo '-- edited' >> '$first_file'"
scenario "(c) merged migration deleted" fail \
  "git rm -q '$first_file'"
scenario "(c) merged migration renamed" fail \
  "git mv '$first_file' '$MIGRATIONS/20990101000000_renamed.sql'"
scenario "duplicate version added twice in one PR" fail \
  "echo 'select 1;' > $MIGRATIONS/${after}_a.sql; echo 'select 2;' > $MIGRATIONS/${after}_b.sql"
scenario "two new migrations in order" pass \
  "echo 'select 1;' > $MIGRATIONS/${after}_a.sql; echo 'select 2;' > $MIGRATIONS/$((after + 1))_b.sql"
scenario "new migration with a malformed name" fail \
  "echo 'select 1;' > $MIGRATIONS/new_without_version.sql"
scenario "non-migration change only" pass "echo hi > README.md"

# A non-migration file in the base's migrations dir must not become the "newest
# version" (letters sort after digits) and must not mask the order check.
git -C "$REPO" checkout -q -B develop-readme develop
echo "notes" >"$REPO/$MIGRATIONS/README.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "develop with README"
set +e
(cd "$REPO" && git checkout -q -B pr-readme develop-readme \
  && echo 'select 1;' >"$MIGRATIONS/${after}_new.sql" && git add -A \
  && git commit -q -m pr && "$SCRIPT" develop-readme >/dev/null 2>&1)
rc_ok=$?
(cd "$REPO" && git checkout -q -B pr-readme2 develop-readme \
  && echo 'select 1;' >"$MIGRATIONS/${before}_late.sql" && git add -A \
  && git commit -q -m pr && "$SCRIPT" develop-readme >/dev/null 2>&1)
rc_bad=$?
set -e
if [ "$rc_ok" -eq 0 ]; then pass "README in base migrations dir: valid new migration passes"; else fail "README in base migrations dir: valid new migration passes (exit $rc_ok)"; fi
if [ "$rc_bad" -ne 0 ]; then pass "README in base migrations dir: old timestamp still fails"; else fail "README in base migrations dir: old timestamp still fails"; fi

# Base branch without migrations: any version is fine.
git -C "$REPO" checkout -q --orphan empty-base
git -C "$REPO" rm -rq --cached . >/dev/null
rm -rf "${REPO:?}/$MIGRATIONS"
echo "x" >"$REPO/README.md"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "empty base"
git -C "$REPO" checkout -q -b pr-empty
mkdir -p "$REPO/$MIGRATIONS"
echo 'select 1;' >"$REPO/$MIGRATIONS/20260101000000_first.sql"
git -C "$REPO" add -A
git -C "$REPO" commit -q -m "first migration"
if (cd "$REPO" && "$SCRIPT" empty-base >/dev/null 2>&1); then
  pass "base without migrations accepts the first one"
else
  fail "base without migrations accepts the first one"
fi

if (cd "$REPO" && "$SCRIPT" no-such-ref >/dev/null 2>&1); then
  fail "unknown base ref is an error"
else
  pass "unknown base ref is an error"
fi

echo
if [ "$failures" -ne 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
