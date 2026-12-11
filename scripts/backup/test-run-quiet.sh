#!/usr/bin/env bash
# Unit test for run_quiet in scripts/backup/lib.sh.
#
# The point of run_quiet is that child output never reaches the public log, so
# the cases below plant a canary string in stdout and stderr of the child and
# assert it never appears in anything the helper prints.
#
# Usage: scripts/backup/test-run-quiet.sh
# Exits non-zero when any case fails.
set -euo pipefail

LIB="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

CANARY="CANARY-receipt-name-0123456789"
failures=0

fail() {
  echo "FAIL: $1"
  failures=$((failures + 1))
}

# Runs `run_quiet` in a fresh shell and captures stdout+stderr combined.
# usage: run_case <private-dir> <shell snippet using run_quiet>
run_case() {
  local private_dir="$1" snippet="$2"
  BACKUP_PRIVATE_DIR="$private_dir" bash -c "set -euo pipefail; source '$LIB'; $snippet" 2>&1
}

# ---- failing command: canary on stderr and stdout must not leak -------------
status=0
output="$(run_case "$WORK/p1" "run_quiet 'failing tool' bash -c 'echo $CANARY >&2; echo $CANARY; exit 7'")" || status=$?
[ "$status" -eq 7 ] || fail "failing command: exit status $status, expected 7"
case "$output" in *"$CANARY"*) fail "failing command: canary leaked into public output" ;; esac
case "$output" in *"[failing tool] failed (exit 7)"*) ;; *) fail "failing command: expected fixed failure message, got: $output" ;; esac
grep -q "$CANARY" "$WORK"/p1/*.log || fail "failing command: canary should be kept in the private log"

# ---- succeeding command: output also stays private ---------------------------
status=0
output="$(run_case "$WORK/p2" "run_quiet 'ok tool' bash -c 'echo $CANARY; echo $CANARY >&2'")" || status=$?
[ "$status" -eq 0 ] || fail "succeeding command: exit status $status, expected 0"
case "$output" in *"$CANARY"*) fail "succeeding command: canary leaked into public output" ;; esac
[ "$output" = "[ok tool] ok" ] || fail "succeeding command: unexpected output: $output"

# ---- run_quiet_to: stdout goes to the file, stderr stays private -------------
status=0
output="$(run_case "$WORK/p5" "run_quiet_to 'lister' '$WORK/p5/out.txt' bash -c 'echo $CANARY; echo $CANARY-err >&2'")" || status=$?
[ "$status" -eq 0 ] || fail "run_quiet_to: exit status $status, expected 0"
[ "$output" = "[lister] ok" ] || fail "run_quiet_to: unexpected output: $output"
[ "$(cat "$WORK/p5/out.txt")" = "$CANARY" ] || fail "run_quiet_to: stdout file content wrong"
grep -q "$CANARY-err" "$WORK"/p5/*.log || fail "run_quiet_to: stderr should be in the private log"
status=0
output="$(run_case "$WORK/p6" "run_quiet_to 'lister' '$WORK/p6/out.txt' bash -c 'echo $CANARY >&2; exit 3'")" || status=$?
[ "$status" -eq 3 ] || fail "run_quiet_to: exit status $status, expected 3"
case "$output" in *"$CANARY"*) fail "run_quiet_to: canary leaked on failure" ;; esac

# ---- BACKUP_ACCEPT_EXIT: an expected exit code is not reported as a failure --
status=0
output="$(run_case "$WORK/p7" "BACKUP_ACCEPT_EXIT=3 run_quiet 'probe' bash -c 'echo $CANARY >&2; exit 3'")" || status=$?
[ "$status" -eq 3 ] || fail "accepted exit: status $status, expected 3 to be returned"
[ "$output" = "[probe] ok (exit 3, accepted)" ] || fail "accepted exit: unexpected output: $output"
status=0
output="$(run_case "$WORK/p8" "BACKUP_ACCEPT_EXIT=3 run_quiet 'probe' bash -c 'exit 4'")" || status=$?
[ "$output" = "[probe] failed (exit 4)" ] || fail "other exit codes still fail: $output"

# ---- stdin is closed: a command that reads it must not hang ------------------
status=0
output="$(echo "$CANARY" | run_case "$WORK/p3" "run_quiet 'reader' bash -c 'cat >/dev/null; exit 0'")" || status=$?
[ "$status" -eq 0 ] || fail "stdin: exit status $status, expected 0"

# ---- each call gets its own log file ----------------------------------------
run_case "$WORK/p4" "run_quiet one true; run_quiet two true" >/dev/null
[ "$(find "$WORK/p4" -name '*.log' | wc -l)" -eq 2 ] || fail "expected one private log per call"

# ---- private directory is mode 700 -------------------------------------------
mode="$(stat -c '%a' "$WORK/p4")"
[ "$mode" = "700" ] || fail "private directory mode is $mode, expected 700"

# ---- a self-created private directory is removed on exit ---------------------
created="$(RUNNER_TEMP="$WORK" bash -c "set -euo pipefail; source '$LIB'; run_quiet t true >/dev/null; echo \"\$BACKUP_PRIVATE_DIR\"")"
[ -n "$created" ] && [ ! -e "$created" ] || fail "self-created private directory was not removed"

# ---- backup_require_env prints names only ------------------------------------
status=0
output="$(SECRET_VALUE="$CANARY" bash -c "set -euo pipefail; source '$LIB'; unset MISSING_ONE; backup_require_env SECRET_VALUE MISSING_ONE" 2>&1)" || status=$?
[ "$status" -ne 0 ] || fail "backup_require_env should fail for a missing variable"
case "$output" in *MISSING_ONE*) ;; *) fail "backup_require_env should name the missing variable" ;; esac
case "$output" in *"$CANARY"*) fail "backup_require_env leaked a value" ;; esac

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all run_quiet cases passed"
