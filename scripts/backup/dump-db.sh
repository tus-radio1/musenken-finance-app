#!/usr/bin/env bash
# Dump the database with `supabase db dump`, validate it, and write the
# encrypted result.
#
# Usage: dump-db.sh <db-url> <out-dir>
#   <db-url>   percent-encoded Postgres URI (production: the Supabase *session
#              pooler* URI; the runner has no IPv6). Treated as a secret: it is
#              never printed, and neither is anything the CLI prints.
#   <out-dir>  receives roles.sql.gz.age, schema.sql.gz.age, data.sql.gz.age,
#              migrations.sql.gz.age, SHA256SUMS and MANIFEST. Created if
#              missing; it must not already contain a backup.
#
# Environment:
#   BACKUP_AGE_RECIPIENT  age public key (age1...) the dumps are encrypted to
#   BACKUP_PRIVATE_DIR    optional; private scratch directory (see lib.sh)
#
# The four dumps (Issue #75 plan, section 2):
#   roles       --role-only
#   schema      default
#   data        --data-only --use-copy, without the two vector-storage tables
#               Supabase's backup guide excludes
#   migrations  the supabase_migrations schema followed by its data, so a fresh
#               target gets the migration history table too
#
# The plaintext lives only in the private directory (mode 700, the runner's
# ephemeral disk) and is deleted before the script exits, on failure too.
# SHA256SUMS covers the encrypted dumps and MANIFEST (copy-receipts.sh adds the
# receipts inventory). MANIFEST and the log contain no row data: names of tables, row counts, sizes.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

ENCRYPTED_SUFFIX=".sql.gz.age"
DUMP_NAMES=(roles schema data migrations)
# Excluded from the data dump, as in Supabase's backup-restore guide.
EXCLUDED_TABLES=(storage.buckets_vectors storage.vector_indexes)

[ "$#" -eq 2 ] || backup_fail "usage: dump-db.sh <db-url> <out-dir>"
DB_URL="$1"
OUT_DIR="$2"
[ -n "$DB_URL" ] || backup_fail "db-url is empty"

backup_require_commands supabase age gzip sha256sum awk
backup_require_age_recipient
backup_init_private_dir

if [ -d "$OUT_DIR" ] && [ -n "$(ls -A "$OUT_DIR")" ]; then
  backup_fail "output directory is not empty"
fi
mkdir -p "$OUT_DIR"

PLAIN_DIR="$BACKUP_PRIVATE_DIR/plain"
mkdir -p "$PLAIN_DIR"
chmod 700 "$PLAIN_DIR"
backup_register_cleanup "$PLAIN_DIR"

# dump <label> <file> <supabase db dump arguments...>
dump() {
  local label="$1" file="$2"
  shift 2
  run_quiet "dump $label" supabase db dump --db-url "$DB_URL" -f "$file" "$@"
}

exclude_args=()
for table in "${EXCLUDED_TABLES[@]}"; do
  exclude_args+=(-x "$table")
done

dump roles "$PLAIN_DIR/roles.sql" --role-only
dump schema "$PLAIN_DIR/schema.sql"
dump data "$PLAIN_DIR/data.sql" --data-only --use-copy "${exclude_args[@]}"
dump "migration history schema" "$PLAIN_DIR/migrations-schema.part" -s supabase_migrations
dump "migration history data" "$PLAIN_DIR/migrations-data.part" --data-only --use-copy -s supabase_migrations
cat "$PLAIN_DIR/migrations-schema.part" "$PLAIN_DIR/migrations-data.part" >"$PLAIN_DIR/migrations.sql"
rm -f -- "$PLAIN_DIR/migrations-schema.part" "$PLAIN_DIR/migrations-data.part"

"$SCRIPT_DIR/check-dump.sh" "$PLAIN_DIR"

# --- MANIFEST (no data) ---------------------------------------------------------
# Rows per COPY block, so a restore can compare counts. A block runs from
# `COPY ... FROM stdin;` to the `\.` terminator.
copy_counts() {
  awk '
    /^COPY .* FROM stdin;$/ { table = $2; rows = 0; inside = 1; next }
    inside && $0 == "\\." { print table, rows; inside = 0; next }
    inside { rows++ }
  ' "$1"
}

cli_version="$(supabase --version 2>/dev/null | head -n 1)"
git_sha="${GITHUB_SHA:-$(git -C "$SCRIPT_DIR" rev-parse HEAD 2>/dev/null || echo unknown)}"
{
  echo "created_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "git_sha=$git_sha"
  echo "supabase_cli=$cli_version"
  for name in "${DUMP_NAMES[@]}"; do
    echo "plaintext_bytes $name.sql $(wc -c <"$PLAIN_DIR/$name.sql" | tr -d '[:space:]')"
  done
  for name in data migrations; do
    copy_counts "$PLAIN_DIR/$name.sql" | sed "s/^/copy_rows $name.sql /"
  done
} >"$OUT_DIR/MANIFEST"

# --- compress, encrypt, checksum, remove plaintext --------------------------------
for name in "${DUMP_NAMES[@]}"; do
  run_quiet_to "compress $name" "$PLAIN_DIR/$name.sql.gz" gzip -9 -c "$PLAIN_DIR/$name.sql"
  run_quiet "encrypt $name" age -r "$BACKUP_AGE_RECIPIENT" -o "$OUT_DIR/$name$ENCRYPTED_SUFFIX" "$PLAIN_DIR/$name.sql.gz"
done
(
  cd "$OUT_DIR"
  sha256sum -- *"$ENCRYPTED_SUFFIX" MANIFEST >SHA256SUMS
)
rm -rf -- "$PLAIN_DIR"

backup_log "dump-db: wrote ${#DUMP_NAMES[@]} encrypted dumps, SHA256SUMS and MANIFEST"
