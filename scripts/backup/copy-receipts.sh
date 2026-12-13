#!/usr/bin/env bash
# Copy the production `receipts` bucket to the encrypted destination, verify it,
# and write the encrypted per-run inventory.
#
# Usage: copy-receipts.sh <run-dir>
#   <run-dir>  the directory dump-db.sh wrote (it receives
#              receipts-inventory.txt.gz.age, and its SHA256SUMS is extended)
#
# Run it AFTER dump-db.sh, so that every object the dump references already
# existed when the copy started.
#
# Environment: everything rclone-env.sh requires, plus BACKUP_AGE_RECIPIENT.
#
# Additive only: `rclone copy --ignore-existing`, never `sync`, nothing is
# deleted at the destination. Verification compares the set of object NAMES
# (counts alone could match two different sets). Receipt object names can
# identify people, so they only ever reach private files; the public log gets
# counts and fixed messages (see lib.sh).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"
# shellcheck source=rclone-env.sh
source "$SCRIPT_DIR/rclone-env.sh"

# rclone exit code 3: "directory not found". A destination that does not exist
# yet is simply empty.
RCLONE_EXIT_DIRECTORY_NOT_FOUND=3
INVENTORY_FILE="receipts-inventory.txt.gz.age"

[ "$#" -eq 1 ] || backup_fail "usage: copy-receipts.sh <run-dir>"
RUN_DIR="$1"
[ -d "$RUN_DIR" ] || backup_fail "run directory does not exist"

backup_require_commands rclone age gzip comm sort sha256sum
backup_require_age_recipient
backup_configure_rclone
backup_init_private_dir

NAMES_DIR="$BACKUP_PRIVATE_DIR/receipt-names"
mkdir -p "$NAMES_DIR"
chmod 700 "$NAMES_DIR"
# Plaintext object names: remove them even when the caller owns the private dir.
backup_register_cleanup "$NAMES_DIR"

count_lines() {
  wc -l <"$1" | tr -d '[:space:]'
}

# list_names <label> <remote:path> <out-file> <missing-ok>
# Writes the sorted, unique object names to <out-file> (a private file).
list_names() {
  local label="$1" remote="$2" out="$3" missing_ok="$4" status=0 accept=""
  local raw="$out.raw"
  if [ "$missing_ok" = "yes" ]; then
    accept="$RCLONE_EXIT_DIRECTORY_NOT_FOUND"
  fi
  BACKUP_ACCEPT_EXIT="$accept" run_quiet_to "$label" "$raw" rclone lsf -R --files-only "$remote" || status=$?
  if [ -n "$accept" ] && [ "$status" -eq "$accept" ]; then
    : >"$out"
    return 0
  fi
  [ "$status" -eq 0 ] || return "$status"
  LC_ALL=C sort -u "$raw" >"$out"
}

SOURCE="SUPA:$BACKUP_S3_BUCKET"
DESTINATION="RECEIPTS:"

# Known limitation: a receipt uploaded between the copy and the source listing
# below shows up as a false "missing=1". Rare at the scheduled time (Mon 03:17
# JST); re-run the workflow.
list_names "list destination before copy" "$DESTINATION" "$NAMES_DIR/before.txt" yes
run_quiet "copy receipts (additive)" rclone copy "$SOURCE" "$DESTINATION" --ignore-existing
list_names "list source" "$SOURCE" "$NAMES_DIR/source.txt" no
list_names "list destination after copy" "$DESTINATION" "$NAMES_DIR/after.txt" yes

source_count="$(count_lines "$NAMES_DIR/source.txt")"
before_count="$(count_lines "$NAMES_DIR/before.txt")"
after_count="$(count_lines "$NAMES_DIR/after.txt")"
new_count="$(LC_ALL=C comm -13 "$NAMES_DIR/before.txt" "$NAMES_DIR/after.txt" | wc -l | tr -d '[:space:]')"
missing_count="$(LC_ALL=C comm -23 "$NAMES_DIR/source.txt" "$NAMES_DIR/after.txt" | wc -l | tr -d '[:space:]')"

backup_log "receipts: source=$source_count destination_before=$before_count destination_after=$after_count newly_copied=$new_count missing=$missing_count"
# An empty source next to a populated destination means the S3 keys, endpoint or
# bucket point at the wrong project (a healthy empty set would "verify" fine).
# Never treat that as a successful backup.
if [ "$source_count" -eq 0 ] && [ "$before_count" -gt 0 ]; then
  backup_fail "receipts: the source is empty but the destination already has $before_count object(s)"
fi
if [ "$missing_count" -ne 0 ]; then
  backup_fail "receipts: $missing_count source object(s) are missing at the destination"
fi

# Per-generation inventory for restores (the names are PII-adjacent, so it is
# encrypted like the dumps), covered by the run's SHA256SUMS.
run_quiet_to "compress inventory" "$NAMES_DIR/source.txt.gz" gzip -9 -c "$NAMES_DIR/source.txt"
run_quiet "encrypt inventory" age -r "$BACKUP_AGE_RECIPIENT" -o "$RUN_DIR/$INVENTORY_FILE" "$NAMES_DIR/source.txt.gz"
(
  cd "$RUN_DIR"
  # Replace a line left by an earlier run on the same directory, so the file
  # never holds two different hashes for the inventory.
  if [ -f SHA256SUMS ]; then
    grep -v -F "  $INVENTORY_FILE" SHA256SUMS >SHA256SUMS.tmp || true
    mv SHA256SUMS.tmp SHA256SUMS
  fi
  sha256sum -- "$INVENTORY_FILE" >>SHA256SUMS
)
backup_log "receipts: inventory written ($source_count names)"
