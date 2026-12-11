#!/usr/bin/env bash
# Harness for scripts/ci/deploy-tip-check.sh: stubbed `gh` serving JSON
# fixtures, real jq filters (local jq, or the jq container when jq is missing).
#
# Usage: scripts/ci/test-deploy-tip-check.sh
# Exits non-zero when any case fails.
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/deploy-tip-check.sh"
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

SHA_OLD="1111111111111111111111111111111111111111"
SHA_TIP="2222222222222222222222222222222222222222"

mkdir -p "$WORK/bin"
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
  repos/o/r/git/ref/heads/develop) name="ref" ;;
  repos/o/r/compare/*...*) name="compare" ;;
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

failures=0
output_file="$WORK/github_output"
FIXTURES="$WORK/fixtures"
export FIXTURES

reset_fixtures() {
  rm -rf "$FIXTURES"
  mkdir -p "$FIXTURES"
  : >"$output_file"
}
tip_is() { printf '{"object":{"sha":"%s"}}\n' "$1" >"$FIXTURES/ref.json"; }
# compare_is <status> <file-json>...
compare_is() {
  local status=$1 joined="" f
  shift
  for f in "$@"; do joined="${joined:+$joined,}$f"; done
  printf '{"status":"%s","files":[%s]}\n' "$status" "$joined" >"$FIXTURES/compare.json"
}
file() { printf '{"filename":"%s"}' "$1"; }
renamed() { printf '{"filename":"%s","previous_filename":"%s"}' "$1" "$2"; }

run_script() { # run_script [args]; sets RC and OUT
  set +e
  OUT=$(PATH="$WORK/bin:$PATH" GITHUB_REPOSITORY=o/r GITHUB_SHA="$SHA_OLD" \
    GITHUB_REF_NAME=develop GITHUB_OUTPUT="$output_file" "$SCRIPT" "$@" 2>&1)
  RC=$?
  set -e
}

pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1: $2"; failures=$((failures + 1)); }

# expect <name> <zero|nonzero> <deployable=true|deployable=false|none>
expect() {
  local name=$1 want_rc=$2 want=$3
  if [ "$want_rc" = zero ] && [ "$RC" -ne 0 ]; then
    fail "$name" "expected exit 0, got $RC: $OUT"
  elif [ "$want_rc" = nonzero ] && [ "$RC" -eq 0 ]; then
    fail "$name" "expected non-zero exit, got 0"
  elif [ "$want" = none ] && grep -q '^deployable=' "$output_file"; then
    fail "$name" "expected no deployable= line, found: $(cat "$output_file")"
  elif [ "$want" != none ] && ! grep -qx "$want" "$output_file"; then
    fail "$name" "expected '$want', output file: $(cat "$output_file")"
  else
    pass "$name"
  fi
}

reset_fixtures
tip_is "$SHA_OLD"
run_script
expect "tip == GITHUB_SHA -> deployable=true" zero deployable=true
if grep -q '/compare/' "$FIXTURES/calls.log"; then
  fail "tip == GITHUB_SHA skips compare" "compare was called"
else
  pass "tip == GITHUB_SHA skips compare"
fi

reset_fixtures
tip_is "$SHA_TIP"
compare_is ahead "$(file docs/manual/a.md)" "$(file supabase/config.toml)"
run_script
expect "ahead, no migration changed -> deployable=true" zero deployable=true

reset_fixtures
tip_is "$SHA_TIP"
echo '{"status":"ahead"}' >"$FIXTURES/compare.json"
run_script
expect "ahead, no files at all -> deployable=true" zero deployable=true

reset_fixtures
tip_is "$SHA_TIP"
compare_is ahead "$(file README.md)" "$(file supabase/migrations/20261212000000_x.sql)"
run_script
expect "ahead, migration added -> deployable=false" zero deployable=false
case "$OUT" in *"::notice::"*) pass "not deployable is a notice in gate mode" ;; *) fail "notice" "$OUT" ;; esac

reset_fixtures
tip_is "$SHA_TIP"
compare_is ahead "$(renamed docs/old.sql supabase/migrations/20261212000000_x.sql)"
run_script
expect "ahead, file renamed out of migrations -> deployable=false" zero deployable=false

reset_fixtures
tip_is "$SHA_TIP"
compare_is ahead "$(renamed supabase/migrations/20261212000000_x.sql docs/x.sql)"
run_script
expect "ahead, file renamed into migrations -> deployable=false" zero deployable=false

reset_fixtures
tip_is "$SHA_TIP"
compare_is diverged "$(file README.md)"
run_script
expect "diverged -> deployable=false" zero deployable=false

reset_fixtures
tip_is "$SHA_TIP"
compare_is behind "$(file README.md)"
run_script
expect "behind -> deployable=false" zero deployable=false

reset_fixtures
tip_is "$SHA_TIP"
files=()
for i in $(seq 1 300); do files+=("$(file "docs/f$i.md")"); done
compare_is ahead "${files[@]}"
run_script
expect "ahead with a full 300-file page -> deployable=false" zero deployable=false

reset_fixtures
touch "$FIXTURES/ref.fail"
run_script
expect "branch ref call fails -> non-zero, no deployable= line" nonzero none

reset_fixtures
tip_is "$SHA_TIP"
touch "$FIXTURES/compare.fail"
run_script
expect "compare call fails -> non-zero, no deployable= line" nonzero none

reset_fixtures
tip_is "$SHA_TIP"
compare_is ahead "$(file supabase/migrations/20261212000000_x.sql)"
run_script --require
expect "--require, not deployable -> exit 1, deployable=false" nonzero deployable=false
case "$OUT" in *"::error::"*) pass "--require reports an error annotation" ;; *) fail "error annotation" "$OUT" ;; esac

reset_fixtures
tip_is "$SHA_TIP"
compare_is ahead "$(file README.md)"
run_script --require
expect "--require, deployable -> exit 0" zero deployable=true

reset_fixtures
run_script --bogus
expect "unknown argument -> non-zero" nonzero none

echo
if [ "$failures" -ne 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all cases passed"
