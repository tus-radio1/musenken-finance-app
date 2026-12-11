#!/usr/bin/env bash
# Fixture-based unit test for scripts/backup/check-dump.sh.
#
# Builds a minimal valid set of dumps in a temp dir, then breaks one thing per
# case and asserts that check-dump.sh fails, names the right rule, and never
# prints file content (a canary string planted in the fixtures).
#
# Usage: scripts/backup/test-check-dump.sh
# Exits non-zero when any case fails.
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/check-dump.sh"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

CANARY="CANARY-row-content-9876543210"
failures=0

fail() {
  echo "FAIL: $1"
  failures=$((failures + 1))
}

write_footer() {
  cat <<'FOOTER'
--
-- PostgreSQL database dump complete
--

-- \unrestrict abcDEF123

RESET ALL;
FOOTER
}

# Writes a complete, valid set of dumps into $1.
make_valid() {
  local dir="$1"
  mkdir -p "$dir"
  cat >"$dir/roles.sql" <<'SQL'
SET default_transaction_read_only = off;
ALTER ROLE "anon" SET "statement_timeout" TO '3s';

RESET ALL;
SQL
  cat >"$dir/schema.sql" <<'SQL'
CREATE TABLE IF NOT EXISTS "public"."transactions" (
    "id" "uuid" NOT NULL
);
CREATE TABLE IF NOT EXISTS "public"."fiscal_years" (
    "year" integer NOT NULL
);
ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES TO "anon";
SQL
  {
    cat <<SQL
COPY "auth"."users" ("id") FROM stdin;
$CANARY
\.
COPY "public"."fiscal_years" ("year") FROM stdin;
2026
\.
COPY "public"."transactions" ("id") FROM stdin;
$CANARY
\.
SQL
    write_footer
  } >"$dir/data.sql"
  {
    cat <<'SQL'
CREATE TABLE IF NOT EXISTS "supabase_migrations"."schema_migrations" (
    "version" "text" NOT NULL
);
COPY "supabase_migrations"."schema_migrations" ("version") FROM stdin;
20260101000000
\.
SQL
    write_footer
  } >"$dir/migrations.sql"
}

# expect_ok <case name> <dir>
expect_ok() {
  local name="$1" dir="$2" status=0 output
  output="$("$SCRIPT" "$dir" 2>&1)" || status=$?
  [ "$status" -eq 0 ] || fail "$name: expected success, exit $status: $output"
}

# expect_rule <case name> <dir> <rule fragment>
expect_rule() {
  local name="$1" dir="$2" rule="$3" status=0 output
  output="$("$SCRIPT" "$dir" 2>&1)" || status=$?
  [ "$status" -ne 0 ] || fail "$name: expected failure, got success"
  case "$output" in
    *"FAIL: "*"$rule"*) ;;
    *) fail "$name: expected rule '$rule' in output, got: $output" ;;
  esac
  case "$output" in
    *"$CANARY"*) fail "$name: output leaked file content" ;;
  esac
}

# new_case <name>: fresh valid copy in $WORK/<name>
new_case() {
  make_valid "$WORK/$1"
  echo "$WORK/$1"
}

# ---- happy path ---------------------------------------------------------------
dir="$(new_case happy)"
expect_ok "valid dumps" "$dir"

# ---- empty or missing files ---------------------------------------------------
for name in roles schema data migrations; do
  dir="$(new_case "empty-$name")"
  : >"$dir/$name.sql"
  expect_rule "empty $name.sql" "$dir" "$name.sql is missing or empty"

  dir="$(new_case "missing-$name")"
  rm "$dir/$name.sql"
  expect_rule "missing $name.sql" "$dir" "$name.sql is missing or empty"
done

# ---- roles ----------------------------------------------------------------------
dir="$(new_case roles-no-settings)"
printf 'RESET ALL;\n' >"$dir/roles.sql"
expect_rule "roles without ALTER ROLE" "$dir" "roles.sql has role settings"

dir="$(new_case roles-truncated)"
printf 'ALTER ROLE "anon" SET "statement_timeout" TO '"'"'3s'"'"';\n' >"$dir/roles.sql"
expect_rule "roles without RESET ALL" "$dir" "roles.sql ends with RESET ALL"

# ---- schema ---------------------------------------------------------------------
for table in transactions fiscal_years; do
  dir="$(new_case "schema-no-$table")"
  grep -v "\"$table\"" "$dir/schema.sql" >"$dir/schema.tmp" && mv "$dir/schema.tmp" "$dir/schema.sql"
  expect_rule "schema without $table" "$dir" "schema.sql creates public.$table"
done

dir="$(new_case schema-cut-mid-statement)"
head -n -1 "$dir/schema.sql" >"$dir/schema.tmp"
printf 'ALTER DEFAULT PRIVILEGES FOR ROLE "postgres" IN SCHEMA "public" GRANT ALL ON TABLES' >>"$dir/schema.tmp"
mv "$dir/schema.tmp" "$dir/schema.sql"
expect_rule "schema cut in a statement" "$dir" "schema.sql ends with a finished statement"

dir="$(new_case schema-no-default-privileges)"
head -n -1 "$dir/schema.sql" >"$dir/schema.tmp" && mv "$dir/schema.tmp" "$dir/schema.sql"
expect_rule "schema without default privileges" "$dir" "schema.sql ends with default privileges"

# ---- data -----------------------------------------------------------------------
dir="$(new_case data-no-footer)"
grep -v "dump complete" "$dir/data.sql" >"$dir/data.tmp" && mv "$dir/data.tmp" "$dir/data.sql"
expect_rule "data without footer" "$dir" "data.sql has a complete footer"

dir="$(new_case data-truncated)"
head -n 6 "$dir/data.sql" >"$dir/data.tmp" && mv "$dir/data.tmp" "$dir/data.sql"
expect_rule "data truncated" "$dir" "data.sql has a complete footer"

dir="$(new_case data-extra-after-footer)"
printf 'INSERT INTO t VALUES (1);\n' >>"$dir/data.sql"
expect_rule "data with statements after footer" "$dir" "data.sql has a complete footer"

for table in '"public"."transactions"' '"public"."fiscal_years"' '"auth"."users"'; do
  dir="$(new_case "data-no-${table//[\".]/_}")"
  sed "s/^COPY $table /COPY \"x\".\"y\" /" "$dir/data.sql" >"$dir/data.tmp" && mv "$dir/data.tmp" "$dir/data.sql"
  expect_rule "data without COPY $table" "$dir" "data.sql copies $table"
done

# ---- migration history ----------------------------------------------------------
dir="$(new_case migrations-no-table)"
sed '/^CREATE TABLE/,/^);/d' "$dir/migrations.sql" >"$dir/migrations.tmp" && mv "$dir/migrations.tmp" "$dir/migrations.sql"
expect_rule "migrations without CREATE TABLE" "$dir" "migrations.sql creates schema_migrations"

dir="$(new_case migrations-no-copy)"
sed 's/^COPY "supabase_migrations"/COPY "x"/' "$dir/migrations.sql" >"$dir/migrations.tmp" && mv "$dir/migrations.tmp" "$dir/migrations.sql"
expect_rule "migrations without COPY" "$dir" "migrations.sql copies schema_migrations"

dir="$(new_case migrations-no-footer)"
grep -v "dump complete" "$dir/migrations.sql" >"$dir/migrations.tmp" && mv "$dir/migrations.tmp" "$dir/migrations.sql"
expect_rule "migrations without footer" "$dir" "migrations.sql has a complete footer"

# ---- usage ----------------------------------------------------------------------
status=0
"$SCRIPT" >/dev/null 2>&1 || status=$?
[ "$status" -ne 0 ] || fail "no arguments should fail"
status=0
"$SCRIPT" "$WORK/does-not-exist" >/dev/null 2>&1 || status=$?
[ "$status" -ne 0 ] || fail "missing directory should fail"

if [ "$failures" -gt 0 ]; then
  echo "$failures case(s) failed"
  exit 1
fi
echo "all check-dump cases passed"
