#!/usr/bin/env bash
# Unit-style harness for scripts/ci/db-deploy-needed.sh.
#
# Runs the script in a throwaway git repo with a stubbed `gh` on PATH, so no
# network or token is needed. The stub serves JSON fixtures and applies the
# script's own `--jq` filter with a real jq (local jq, or the jq container when
# jq is not installed), so the filters are exercised too.
#
# Usage: scripts/ci/test-db-deploy-needed.sh
# Exits non-zero when any case fails.
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/db-deploy-needed.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stub gets the jq command as a plain string (bash cannot export arrays).
if command -v jq >/dev/null 2>&1; then
  JQ_STR="jq"
else
  # -e: the filters read `env.*`, so the container needs the variables.
  JQ_STR="docker run --rm -i -e MIGRATIONS_PREFIX -e DEPLOY_ENVIRONMENT -e GITHUB_REF_NAME ghcr.io/jqlang/jq:latest"
fi
export JQ_STR

# ---- stub `gh` ---------------------------------------------------------------
# Serves $FIXTURES/deployments.json and $FIXTURES/statuses-<id>.json. A sibling
# file named *.fail makes that call exit 1 (an API error).
mkdir -p "$WORK/bin" "$WORK/fixtures"
cat >"$WORK/bin/gh" <<'STUB'
#!/usr/bin/env bash
set -euo pipefail
[ "$1" = "api" ] || { echo "stub gh: unsupported: $*" >&2; exit 64; }
url="$2"
shift 2
filter=""
while [ $# -gt 0 ]; do
  case "$1" in
    --jq) filter="$2"; shift 2 ;;
    *) echo "stub gh: unsupported arg: $1" >&2; exit 64 ;;
  esac
done
case "$url" in
  repos/*/deployments/*/statuses*)
    id="${url#*/deployments/}"
    id="${id%%/*}"
    name="statuses-$id" ;;
  repos/*/deployments\?*)
    # The query must carry both filters: `environment` alone folds case and
    # also returns the Vercel integration's records.
    case "$url" in
      *"environment=staging&ref=develop&"*) ;;
      *) echo "stub gh: deployments query lacks environment/ref: $url" >&2; exit 64 ;;
    esac
    name="deployments" ;;
  *) echo "stub gh: unexpected url: $url" >&2; exit 64 ;;
esac
echo "$url" >>"$FIXTURES/calls.log"
if [ -e "$FIXTURES/$name.fail" ]; then
  echo "stub gh: simulated API error for $name" >&2
  exit 1
fi
# shellcheck disable=SC2086 # word splitting of the command string is intended
$JQ_STR -r "$filter" <"$FIXTURES/$name.json"
STUB
chmod +x "$WORK/bin/gh"

# ---- temp repo: A (migration m1) -> B (migration m2) -> C (docs only) --------
REPO="$WORK/repo"
git init -q "$REPO"
git -C "$REPO" config user.email test@example.com
git -C "$REPO" config user.name test
git -C "$REPO" config core.autocrlf false
mkdir -p "$REPO/supabase/migrations"
commit() { # commit <message>
  git -C "$REPO" add -A
  git -C "$REPO" commit -q -m "$1"
  git -C "$REPO" rev-parse HEAD
}
echo "select 1;" >"$REPO/supabase/migrations/20260101000000_m1.sql"
SHA_A=$(commit A)
echo "select 2;" >"$REPO/supabase/migrations/20260102000000_m2.sql"
SHA_B=$(commit B)
echo "docs" >"$REPO/README.md"
SHA_C=$(commit C)
UNKNOWN_SHA="0123456789abcdef0123456789abcdef01234567"

# ---- helpers -----------------------------------------------------------------
failures=0
output_file="$WORK/github_output"

reset_fixtures() {
  rm -rf "$WORK/fixtures"
  mkdir -p "$WORK/fixtures"
  : >"$output_file"
}

# deployments_json <id:sha[:environment:ref:app-slug]> ...  (newest first)
# Defaults: environment=staging, ref=develop, app-slug=github-actions
# (app-slug "none" -> performed_via_github_app: null).
deployments_json() {
  local first=1 spec id sha env ref slug app
  printf '['
  for spec in "$@"; do
    IFS=: read -r id sha env ref slug <<<"$spec"
    env=${env:-staging}
    ref=${ref:-develop}
    slug=${slug:-github-actions}
    if [ "$slug" = none ]; then app=null; else app="{\"slug\":\"$slug\"}"; fi
    [ "$first" = 1 ] || printf ','
    first=0
    printf '{"id":%s,"sha":"%s","environment":"%s","ref":"%s","performed_via_github_app":%s}' \
      "$id" "$sha" "$env" "$ref" "$app"
  done
  printf ']\n'
}

# statuses <id> <state> ... (newest first)
statuses_json() {
  local id=$1 first=1 state
  shift
  printf '[' >"$WORK/fixtures/statuses-$id.json"
  for state in "$@"; do
    [ "$first" = 1 ] || printf ',' >>"$WORK/fixtures/statuses-$id.json"
    first=0
    printf '{"state":"%s"}' "$state" >>"$WORK/fixtures/statuses-$id.json"
  done
  printf ']\n' >>"$WORK/fixtures/statuses-$id.json"
}

run_script() { # sets RC and OUT
  set +e
  OUT=$(cd "$REPO" && PATH="$WORK/bin:$PATH" FIXTURES="$WORK/fixtures" \
    GITHUB_REPOSITORY=o/r GITHUB_SHA="$1" GITHUB_REF_NAME=develop \
    GITHUB_OUTPUT="$output_file" DEPLOY_ENVIRONMENT=staging "$SCRIPT" 2>&1)
  RC=$?
  set -e
}

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1: $2"; failures=$((failures + 1)); }

expect_output() { # expect_output <name> <rc> <deploy-line|none>
  local name=$1 want_rc=$2 want=$3 got
  got=$(grep -c '^deploy=' "$output_file" || true)
  if [ "$want_rc" = "zero" ] && [ "$RC" -ne 0 ]; then
    fail "$name" "expected exit 0, got $RC: $OUT"
  elif [ "$want_rc" = "nonzero" ] && [ "$RC" -eq 0 ]; then
    fail "$name" "expected non-zero exit, got 0"
  elif [ "$want" = "none" ] && [ "$got" != 0 ]; then
    fail "$name" "expected no deploy= line, found: $(cat "$output_file")"
  elif [ "$want" != "none" ] && ! grep -qx "$want" "$output_file"; then
    fail "$name" "expected '$want', output file: $(cat "$output_file")"
  else
    pass "$name"
  fi
}

# ---- cases -------------------------------------------------------------------
reset_fixtures
deployments_json >"$WORK/fixtures/deployments.json"
run_script "$SHA_C"
expect_output "no deployment history -> deploy=true" zero "deploy=true"
if grep -q 'deployments?environment=staging&ref=develop&per_page=' "$WORK/fixtures/calls.log"; then
  pass "deployments query carries environment and ref filters"
else
  fail "deployments query carries environment and ref filters" "$(cat "$WORK/fixtures/calls.log")"
fi

reset_fixtures
deployments_json "1:$SHA_B" >"$WORK/fixtures/deployments.json"
statuses_json 1 success
run_script "$SHA_C"
expect_output "last success sha, no migration diff -> deploy=false" zero "deploy=false"

reset_fixtures
deployments_json "1:$SHA_A" >"$WORK/fixtures/deployments.json"
statuses_json 1 success
run_script "$SHA_C"
expect_output "last success sha, migration diff -> deploy=true" zero "deploy=true"

reset_fixtures
deployments_json "1:$UNKNOWN_SHA" >"$WORK/fixtures/deployments.json"
statuses_json 1 success
run_script "$SHA_C"
expect_output "unknown success sha -> deploy=true" zero "deploy=true"

reset_fixtures
deployments_json "1:$SHA_B" >"$WORK/fixtures/deployments.json"
touch "$WORK/fixtures/deployments.fail"
run_script "$SHA_C"
expect_output "deployments list call fails -> non-zero, no deploy= line" nonzero none

reset_fixtures
deployments_json "1:$SHA_B" >"$WORK/fixtures/deployments.json"
touch "$WORK/fixtures/statuses-1.fail"
run_script "$SHA_C"
expect_output "statuses call fails -> non-zero, no deploy= line" nonzero none

reset_fixtures
pairs=()
for i in $(seq 1 30); do
  pairs+=("$i:$SHA_B")
done
deployments_json "${pairs[@]}" >"$WORK/fixtures/deployments.json"
for i in $(seq 1 30); do
  statuses_json "$i" failure
done
run_script "$SHA_C"
expect_output "30 non-success records -> deploy=true" zero "deploy=true"

# inactive / failure / pending / empty statuses are skipped; the older success
# (sha A) is the baseline, so migration m2 (added in B) is pending. Picking the
# newer inactive record (sha B) would wrongly give deploy=false.
reset_fixtures
deployments_json "4:$SHA_B" "3:$SHA_B" "2:$SHA_B" "1:$SHA_A" >"$WORK/fixtures/deployments.json"
statuses_json 4 inactive
statuses_json 3 failure
statuses_json 2 in_progress queued
statuses_json 1 success
run_script "$SHA_C"
expect_output "latest status inactive/failure/in_progress -> keeps searching older" zero "deploy=true"

reset_fixtures
deployments_json "2:$SHA_B" "1:$SHA_A" >"$WORK/fixtures/deployments.json"
echo '[]' >"$WORK/fixtures/statuses-2.json"
statuses_json 1 success
run_script "$SHA_C"
expect_output "record with no statuses is skipped" zero "deploy=true"

# Only the latest status counts: success followed by inactive is not a baseline.
reset_fixtures
deployments_json "2:$SHA_B" >"$WORK/fixtures/deployments.json"
statuses_json 2 inactive success
run_script "$SHA_C"
expect_output "success superseded by inactive is not a baseline" zero "deploy=true"

# Newest success wins even when an older success exists.
reset_fixtures
deployments_json "2:$SHA_B" "1:$SHA_A" >"$WORK/fixtures/deployments.json"
statuses_json 2 success
statuses_json 1 success
run_script "$SHA_C"
expect_output "newest success is the baseline" zero "deploy=false"
if grep -q 'deployments/1/statuses' "$WORK/fixtures/calls.log"; then
  fail "newest success stops the search" "queried the older record"
else
  pass "newest success stops the search"
fi

# Foreign records: the environment filter folds case, so a Vercel `Production`
# success (ref = a sha, vercel[bot]) can sit in the response. Here the newer
# foreign record has sha B (no diff to C) and the older Actions record has sha A
# (migration m2 pending): trusting the foreign one would wrongly skip the deploy.
reset_fixtures
deployments_json "2:$SHA_B:staging:$SHA_B:vercel" "1:$SHA_A" >"$WORK/fixtures/deployments.json"
statuses_json 2 success
statuses_json 1 success
run_script "$SHA_C"
expect_output "foreign app (vercel) success is ignored" zero "deploy=true"

reset_fixtures
deployments_json "3:$SHA_B:Production:$SHA_B:github-actions" \
  "2:$SHA_B:staging:other-branch:github-actions" "1:$SHA_B:staging:develop:none" \
  >"$WORK/fixtures/deployments.json"
statuses_json 3 success
statuses_json 2 success
statuses_json 1 success
run_script "$SHA_C"
expect_output "only filtered-out records (env case, other ref, no app) -> deploy=true" zero "deploy=true"
if grep -q 'deployments/[0-9]*/statuses' "$WORK/fixtures/calls.log"; then
  fail "filtered-out records are not queried" "$(cat "$WORK/fixtures/calls.log")"
else
  pass "filtered-out records are not queried"
fi

echo
if [ "$failures" -ne 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
