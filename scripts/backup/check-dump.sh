#!/usr/bin/env bash
# Validate the plaintext dumps written by dump-db.sh, before they are encrypted.
#
# Usage: check-dump.sh <dir>
#   <dir> holds roles.sql, schema.sql, data.sql and migrations.sql.
#
# This is a sanity check for a truncated or empty dump, not a restore test: the
# `supabase db dump` exit status is the primary signal. Each rule has a fixed
# name. A failure prints the rule name only, never file content or line numbers,
# because the public log of this repository is world-readable.
#
# What a complete dump looks like was measured with Supabase CLI 2.121.0:
# - data and the migration-history data end with "PostgreSQL database dump
#   complete" followed only by comments, `\unrestrict` and `RESET ALL;`;
# - the CLI strips the footer from schema-only dumps, so a complete schema dump
#   is recognised by ending with ALTER DEFAULT PRIVILEGES (pg_dump emits these
#   last) in a finished statement;
# - the role dump ends with `RESET ALL;`.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

SCHEMA_TAIL_LINES=60
DUMP_COMPLETE_MARKER="-- PostgreSQL database dump complete"

[ "$#" -eq 1 ] || backup_fail "usage: check-dump.sh <dir>"
DUMP_DIR="$1"
[ -d "$DUMP_DIR" ] || backup_fail "dump directory does not exist"

failed=0

rule_failed() {
  backup_log "check-dump: FAIL: $1"
  failed=$((failed + 1))
}

last_nonblank_line() {
  grep -v '^[[:space:]]*$' "$1" | tail -n 1
}

# The dump-complete marker must exist, and nothing but comments, `\unrestrict`
# and `RESET ALL;` may follow the last one.
has_complete_footer() {
  awk -v marker="$DUMP_COMPLETE_MARKER" '
    $0 == marker { seen = 1; bad = 0; next }
    seen && $0 != "" && $0 != "--" && $0 != "RESET ALL;" \
      && substr($0, 1, 15) != "-- \\unrestrict " && substr($0, 1, 12) != "\\unrestrict " { bad = 1 }
    END { exit !(seen && !bad) }
  ' "$1"
}

contains_fixed() {
  grep -qF -- "$2" "$1"
}

# --- non-empty files -----------------------------------------------------------
for name in roles schema data migrations; do
  file="$DUMP_DIR/$name.sql"
  if [ ! -s "$file" ]; then
    rule_failed "$name.sql is missing or empty"
  fi
done
if [ "$failed" -gt 0 ]; then
  exit 1
fi

# --- roles -----------------------------------------------------------------------
contains_fixed "$DUMP_DIR/roles.sql" "ALTER ROLE" || rule_failed "roles.sql has role settings"
[ "$(last_nonblank_line "$DUMP_DIR/roles.sql")" = "RESET ALL;" ] || rule_failed "roles.sql ends with RESET ALL"

# --- schema ----------------------------------------------------------------------
for table in transactions fiscal_years; do
  contains_fixed "$DUMP_DIR/schema.sql" "CREATE TABLE IF NOT EXISTS \"public\".\"$table\"" \
    || rule_failed "schema.sql creates public.$table"
done
case "$(last_nonblank_line "$DUMP_DIR/schema.sql")" in
  *\;) ;;
  *) rule_failed "schema.sql ends with a finished statement" ;;
esac
# A here-string, not a pipe: with pipefail, `grep -q` closing the pipe early
# can make the pipeline report a spurious failure.
schema_tail="$(tail -n "$SCHEMA_TAIL_LINES" "$DUMP_DIR/schema.sql")"
grep -qF "ALTER DEFAULT PRIVILEGES" <<<"$schema_tail" || rule_failed "schema.sql ends with default privileges"

# --- data ------------------------------------------------------------------------
has_complete_footer "$DUMP_DIR/data.sql" || rule_failed "data.sql has a complete footer"
for table in '"public"."transactions"' '"public"."fiscal_years"' '"auth"."users"'; do
  contains_fixed "$DUMP_DIR/data.sql" "COPY $table " || rule_failed "data.sql copies $table"
done

# --- migration history -----------------------------------------------------------
contains_fixed "$DUMP_DIR/migrations.sql" 'CREATE TABLE IF NOT EXISTS "supabase_migrations"."schema_migrations"' \
  || rule_failed "migrations.sql creates schema_migrations"
contains_fixed "$DUMP_DIR/migrations.sql" 'COPY "supabase_migrations"."schema_migrations" ' \
  || rule_failed "migrations.sql copies schema_migrations"
has_complete_footer "$DUMP_DIR/migrations.sql" || rule_failed "migrations.sql has a complete footer"

if [ "$failed" -gt 0 ]; then
  backup_log "check-dump: $failed rule(s) failed"
  exit 1
fi
backup_log "check-dump: ok"
