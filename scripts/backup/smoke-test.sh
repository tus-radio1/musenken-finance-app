#!/usr/bin/env bash
# Secret-free end-to-end smoke test of the backup scripts against the LOCAL
# Supabase stack (Issue #75, PR2). CI runs it in the `db` job; run it locally
# with the stack up (`supabase start`).
#
# It exercises the exact scripts the scheduled job will run:
#   1. dump-db.sh against the local database, an age round trip (decrypt and
#      re-run check-dump.sh), SHA256SUMS verification;
#   2. copy-receipts.sh from the local Storage S3 endpoint into a local
#      directory through an rclone crypt remote, with a small list page size so
#      the listing crosses page boundaries: bytes round trip, a second run
#      transfers nothing, deleting a source object does not delete the copy,
#      the encrypted inventory matches the source;
#   3. failure paths (missing bucket, unwritable destination): the script must
#      fail and its public output must contain no object name.
#
# It needs no secret: every key is a local demo key or generated here.
#
# Environment (optional):
#   SMOKE_SUPABASE_WORKDIR  `--workdir` for `supabase status` when the stack was
#                           started from another directory
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

FIXTURE_COUNT=25
LIST_PAGE_SIZE=10
# More files under ONE prefix than the page size, so a per-directory listing
# (`rclone copy` lists directory by directory) crosses a page boundary too.
PAGED_PREFIX_COUNT=13
NAME_MARKER="smoke-fixture"

WORK="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/backup-smoke.XXXXXX")"
# A read-only directory (failure case below) would stop `rm -rf`.
trap 'chmod -R u+rwX "$WORK" 2>/dev/null || true; backup_cleanup' EXIT
backup_register_cleanup "$WORK"
export BACKUP_PRIVATE_DIR="$WORK/private"
mkdir -p "$BACKUP_PRIVATE_DIR"
chmod 700 "$BACKUP_PRIVATE_DIR"

failures=0
fail() {
  backup_log "SMOKE FAIL: $1"
  failures=$((failures + 1))
}
check() {
  # check <description> <command...>
  local description="$1"
  shift
  if "$@"; then
    backup_log "smoke ok: $description"
  else
    fail "$description"
  fi
}

backup_require_commands supabase age age-keygen rclone gzip gunzip cmp sha256sum

# --- local stack settings ------------------------------------------------------------
status_args=(status -o env)
if [ -n "${SMOKE_SUPABASE_WORKDIR:-}" ]; then
  status_args+=(--workdir "$SMOKE_SUPABASE_WORKDIR")
fi
# `supabase status -o env` prints only local demo credentials, but follow the
# e2e job: mask them and never echo them.
eval "$(supabase "${status_args[@]}" 2>/dev/null)"
backup_require_env DB_URL STORAGE_S3_URL S3_PROTOCOL_ACCESS_KEY_ID S3_PROTOCOL_ACCESS_KEY_SECRET
if [ "${GITHUB_ACTIONS:-}" = "true" ]; then
  echo "::add-mask::$S3_PROTOCOL_ACCESS_KEY_ID"
  echo "::add-mask::$S3_PROTOCOL_ACCESS_KEY_SECRET"
fi

# --- ephemeral keys -------------------------------------------------------------------
KEY_FILE="$WORK/age-key.txt"
age-keygen -o "$KEY_FILE" >/dev/null 2>&1
BACKUP_AGE_RECIPIENT="$(age-keygen -y "$KEY_FILE")"
export BACKUP_AGE_RECIPIENT

obscure() {
  printf '%s' "$1" | rclone obscure -
}
export BACKUP_RCLONE_CRYPT_PASSWORD
export BACKUP_RCLONE_CRYPT_PASSWORD2
BACKUP_RCLONE_CRYPT_PASSWORD="$(obscure "smoke-test-passphrase-one")"
BACKUP_RCLONE_CRYPT_PASSWORD2="$(obscure "smoke-test-passphrase-two")"

export BACKUP_S3_ENDPOINT="$STORAGE_S3_URL"
export BACKUP_S3_REGION="${S3_PROTOCOL_REGION:-local}"
export BACKUP_S3_ACCESS_KEY_ID="$S3_PROTOCOL_ACCESS_KEY_ID"
export BACKUP_S3_SECRET_ACCESS_KEY="$S3_PROTOCOL_ACCESS_KEY_SECRET"
export BACKUP_DEST_LOCAL_DIR="$WORK/destination"
mkdir -p "$BACKUP_DEST_LOCAL_DIR"
# Make the listing cross page boundaries (rclone reads RCLONE_<FLAG> variables).
export RCLONE_S3_LIST_CHUNK="$LIST_PAGE_SIZE"

# shellcheck source=rclone-env.sh
source "$SCRIPT_DIR/rclone-env.sh"
backup_configure_rclone

# =========================================================================================
# 1. Database dump and age round trip
# =========================================================================================
RUN_DIR="$WORK/run"
"$SCRIPT_DIR/dump-db.sh" "$DB_URL" "$RUN_DIR"

check "dump files exist" test -s "$RUN_DIR/SHA256SUMS" -a -s "$RUN_DIR/MANIFEST" \
  -a -s "$RUN_DIR/roles.sql.gz.age" -a -s "$RUN_DIR/schema.sql.gz.age" \
  -a -s "$RUN_DIR/data.sql.gz.age" -a -s "$RUN_DIR/migrations.sql.gz.age"
check "no plaintext SQL left in the output directory" \
  test -z "$(find "$RUN_DIR" -name '*.sql' -o -name '*.sql.gz')"
check "SHA256SUMS covers MANIFEST" grep -qF "  MANIFEST" "$RUN_DIR/SHA256SUMS"
check "SHA256SUMS verifies the encrypted dumps" bash -c "cd '$RUN_DIR' && sha256sum -c --status SHA256SUMS"

ROUND_TRIP="$WORK/roundtrip"
mkdir -p "$ROUND_TRIP"
for name in roles schema data migrations; do
  run_quiet "decrypt $name" age -d -i "$KEY_FILE" -o "$ROUND_TRIP/$name.sql.gz" "$RUN_DIR/$name.sql.gz.age"
  run_quiet_to "gunzip $name" "$ROUND_TRIP/$name.sql" gunzip -c "$ROUND_TRIP/$name.sql.gz"
done
check "decrypted dumps pass check-dump.sh" "$SCRIPT_DIR/check-dump.sh" "$ROUND_TRIP"

# =========================================================================================
# 2. Receipts copy
# =========================================================================================
FIXTURES="$WORK/fixtures"
mkdir -p "$FIXTURES"
for i in $(seq 1 "$FIXTURE_COUNT"); do
  case $((i % 3)) in
    0) dir="member-a/2026/04" ;;
    1) dir="member-b/2026" ;;
    *) dir="member-c" ;;
  esac
  mkdir -p "$FIXTURES/$dir"
  # PNG is allowed by the receipts bucket; the content only has to be unique.
  printf 'smoke-fixture-%s-%s\n' "$i" "$(date -u +%s%N)" >"$FIXTURES/$dir/$NAME_MARKER-$i.png"
done
# Receipt object names are limited to [a-zA-Z0-9._/-] (Storage rejects others).
mkdir -p "$FIXTURES/member-d"
printf 'smoke-fixture-dots\n' >"$FIXTURES/member-d/$NAME_MARKER.with_dots-and_underscores.v2.png"
mkdir -p "$FIXTURES/member-e/2026/05"
for i in $(seq 1 "$PAGED_PREFIX_COUNT"); do
  printf 'smoke-fixture-paged-%s\n' "$i" >"$FIXTURES/member-e/2026/05/$NAME_MARKER-paged-$i.png"
done
EXPECTED_COUNT=$((FIXTURE_COUNT + 1 + PAGED_PREFIX_COUNT))

# The expected counts below assume an empty bucket, which is the case after
# `supabase db reset --local` (the CI job does that first).
run_quiet_to "list local receipts bucket" "$WORK/preexisting.txt" rclone lsf -R --files-only "SUPA:$BACKUP_S3_BUCKET"
if [ -s "$WORK/preexisting.txt" ]; then
  backup_fail "the local receipts bucket is not empty; run 'supabase db reset --local' first"
fi
run_quiet "upload fixtures to local receipts bucket" rclone copy "$FIXTURES" "SUPA:$BACKUP_S3_BUCKET"

copy_output() {
  # copy_output <run-dir> -> public output of one copy-receipts.sh run
  "$SCRIPT_DIR/copy-receipts.sh" "$1" 2>&1
}

first_output="$(copy_output "$RUN_DIR")" || fail "first copy-receipts run failed"
echo "$first_output"
check "first run copied every object" grep -qF "source=$EXPECTED_COUNT destination_before=0 destination_after=$EXPECTED_COUNT newly_copied=$EXPECTED_COUNT missing=0" <<<"$first_output"

mismatches=0
while IFS= read -r -d '' file; do
  relative="${file#"$FIXTURES"/}"
  if ! rclone cat "RECEIPTS:$relative" 2>/dev/null | cmp -s - "$file"; then
    mismatches=$((mismatches + 1))
  fi
done < <(find "$FIXTURES" -type f -print0)
check "every copied object decrypts to the original bytes" test "$mismatches" -eq 0
check "destination names are encrypted" bash -c \
  "! find '$BACKUP_DEST_LOCAL_DIR/receipts' -type f -print | grep -qF '$NAME_MARKER'"

check "inventory is written and covered by SHA256SUMS" bash -c \
  "test -s '$RUN_DIR/receipts-inventory.txt.gz.age' && cd '$RUN_DIR' && sha256sum -c --status SHA256SUMS"
run_quiet "decrypt inventory" age -d -i "$KEY_FILE" -o "$WORK/inventory.txt.gz" "$RUN_DIR/receipts-inventory.txt.gz.age"
run_quiet_to "gunzip inventory" "$WORK/inventory.txt" gunzip -c "$WORK/inventory.txt.gz"
(cd "$FIXTURES" && find . -type f | sed 's|^\./||' | LC_ALL=C sort) >"$WORK/expected-names.txt"
check "inventory lists exactly the source names" cmp -s "$WORK/inventory.txt" "$WORK/expected-names.txt"

second_output="$(copy_output "$RUN_DIR")" || fail "second copy-receipts run failed"
check "second run transfers nothing" grep -qF "destination_before=$EXPECTED_COUNT destination_after=$EXPECTED_COUNT newly_copied=0 missing=0" <<<"$second_output"
check "SHA256SUMS has exactly one inventory line after a re-run" test "$(grep -cF receipts-inventory "$RUN_DIR/SHA256SUMS")" -eq 1

# Additive only: a source object that disappears stays in the backup.
DELETED="member-c/$NAME_MARKER-2.png"
run_quiet "delete one source object" rclone deletefile "SUPA:$BACKUP_S3_BUCKET/$DELETED"
third_output="$(copy_output "$RUN_DIR")" || fail "third copy-receipts run failed"
check "deleted source object is not propagated" grep -qF "source=$((EXPECTED_COUNT - 1)) destination_before=$EXPECTED_COUNT destination_after=$EXPECTED_COUNT newly_copied=0 missing=0" <<<"$third_output"
check "deleted source object is still readable from the backup" bash -c \
  "rclone cat 'RECEIPTS:$DELETED' 2>/dev/null | cmp -s - '$FIXTURES/$DELETED'"

# =========================================================================================
# 3. Failure paths: must fail, and must not print object names
# =========================================================================================
assert_fails_quietly() {
  # assert_fails_quietly <description> <private-dir> <env assignment...> -- (runs copy-receipts.sh)
  local description="$1" private_dir="$2"
  shift 2
  local out status=0
  out="$(env "$@" BACKUP_PRIVATE_DIR="$private_dir" "$SCRIPT_DIR/copy-receipts.sh" "$FAILURE_RUN_DIR" 2>&1)" || status=$?
  LAST_FAILURE_OUTPUT="$out"
  check "$description: exits non-zero" test "$status" -ne 0
  check "$description: public output has no object name" bash -c '! grep -qF "$1" <<<"$2"' _ "$NAME_MARKER" "$out"
  # Informational: shows the test would catch a leak (rclone's own log names objects).
  if grep -qF "$NAME_MARKER" "$private_dir"/*.log 2>/dev/null; then
    backup_log "smoke info: $description: raw rclone log does contain object names (kept private)"
  else
    backup_log "smoke info: $description: raw rclone log has no object names"
  fi
}

LAST_FAILURE_OUTPUT=""
FAILURE_RUN_DIR="$WORK/run-failure"
mkdir -p "$FAILURE_RUN_DIR"
cp "$RUN_DIR/SHA256SUMS" "$FAILURE_RUN_DIR/SHA256SUMS"

# A name under receipts/ that is not valid crypt output (wrong passphrase, or a
# placeholder made in the B2 web UI) must fail the run (strict_names).
JUNK_FILE="$BACKUP_DEST_LOCAL_DIR/receipts/$NAME_MARKER-junk-undecryptable"
printf 'junk\n' >"$JUNK_FILE"
assert_fails_quietly "undecryptable name at the destination" "$WORK/private-strict-names" \
  BACKUP_S3_BUCKET="$BACKUP_S3_BUCKET"
rm -f -- "$JUNK_FILE"

assert_fails_quietly "missing source bucket" "$WORK/private-missing-bucket" \
  BACKUP_S3_BUCKET="smoke-bucket-that-does-not-exist"

# An existing but empty source bucket next to the populated destination (valid
# keys for the wrong project): must fail with the dedicated message, never
# "verify" an empty set. The bucket exists only on the throwaway local stack.
EMPTY_SOURCE_BUCKET="smoke-empty-source"
run_quiet "create empty source bucket" rclone mkdir "SUPA:$EMPTY_SOURCE_BUCKET"
assert_fails_quietly "empty source with populated destination" "$WORK/private-empty-source" \
  BACKUP_S3_BUCKET="$EMPTY_SOURCE_BUCKET"
check "empty source fails with the dedicated message" grep -qF "the source is empty but the destination already has" <<<"$LAST_FAILURE_OUTPUT"
run_quiet "remove empty source bucket" rclone rmdir "SUPA:$EMPTY_SOURCE_BUCKET"

# A new source object plus an unwritable destination makes `rclone copy` fail
# at the point where it names the object.
printf 'smoke-fixture-new\n' >"$FIXTURES/$NAME_MARKER-new.png"
run_quiet "upload one new fixture" rclone copy "$FIXTURES/$NAME_MARKER-new.png" "SUPA:$BACKUP_S3_BUCKET"
if [ "$(id -u)" -ne 0 ]; then
  chmod -R a-w "$BACKUP_DEST_LOCAL_DIR/receipts"
  assert_fails_quietly "unwritable destination" "$WORK/private-unwritable" \
    BACKUP_S3_BUCKET="$BACKUP_S3_BUCKET"
  chmod -R u+rwX "$BACKUP_DEST_LOCAL_DIR/receipts"
else
  backup_log "smoke skipped: unwritable destination case needs a non-root user"
fi

if [ "$failures" -gt 0 ]; then
  backup_log "backup smoke test: $failures check(s) failed"
  exit 1
fi
backup_log "backup smoke test: all checks passed"
