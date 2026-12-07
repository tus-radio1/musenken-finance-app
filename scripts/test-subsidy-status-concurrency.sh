#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if ! command -v psql >/dev/null 2>&1; then
  echo "psql is required for the two-session concurrency check" >&2
  exit 1
fi

status_json="$(supabase status --output json)"
database_url="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["DB_URL"])' <<< "$status_json")"
if [[ "$database_url" != "postgresql://postgres:postgres@127.0.0.1:54322/postgres" ]]; then
  echo "Refusing non-local database URL: $database_url" >&2
  exit 1
fi

test_ids="$(python3 - <<'PY'
import uuid
print("\n".join(str(uuid.uuid4()) for _ in range(4)))
PY
)"
actor_id="$(sed -n '1p' <<< "$test_ids")"
group_id="$(sed -n '2p' <<< "$test_ids")"
status_item_id="$(sed -n '3p' <<< "$test_ids")"
metadata_item_id="$(sed -n '4p' <<< "$test_ids")"
fiscal_year="$(psql "$database_url" -X -At -v ON_ERROR_STOP=1 -c \
  'SELECT year FROM public.fiscal_years WHERE is_current IS TRUE ORDER BY year DESC LIMIT 1')"
if [[ -z "$fiscal_year" ]]; then
  echo "The local database has no current fiscal year" >&2
  exit 1
fi

log_dir="$repo_root/.claude/logs/pr2"
mkdir -p "$log_dir"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
first_a_log="$log_dir/concurrency-status-a-$stamp.log"
first_b_log="$log_dir/concurrency-status-b-$stamp.log"
metadata_log="$log_dir/concurrency-metadata-a-$stamp.log"
second_status_log="$log_dir/concurrency-metadata-b-$stamp.log"

psql "$database_url" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$actor_id" -v group_id="$group_id" \
  -v status_item_id="$status_item_id" -v metadata_item_id="$metadata_item_id" \
  -v fiscal_year="$fiscal_year" <<'SQL'
INSERT INTO auth.users (id, email)
VALUES (:'actor_id'::uuid, :'actor_id' || '@pr2-concurrency.example.test');
INSERT INTO public.profiles (id, name, student_number, grade)
VALUES (:'actor_id'::uuid, 'PR2 concurrency actor', :'actor_id', 2);
INSERT INTO public.accounting_groups (id, name, type)
VALUES (:'group_id'::uuid, 'PR2 concurrency ' || :'group_id', 'general');
INSERT INTO public.user_roles (user_id, role_id)
SELECT :'actor_id'::uuid, role.id
FROM public.roles AS role
WHERE role.name = '会計'
ORDER BY role.id
LIMIT 1;
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, justification, status
) VALUES
  (:'status_item_id'::uuid, 'activity', 1, 'equipment', :'group_id'::uuid, :'actor_id'::uuid,
   :fiscal_year, 'Concurrent status', 1000, 'concurrency check', 'pending'),
  (:'metadata_item_id'::uuid, 'activity', 1, 'equipment', :'group_id'::uuid, :'actor_id'::uuid,
   :fiscal_year, 'Concurrent metadata', 1000, 'concurrency check', 'pending');
SQL

psql "$database_url" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$actor_id" -v item_id="$status_item_id" >"$first_a_log" 2>&1 <<'SQL' &
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', jsonb_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('pr2.item_id', :'item_id', true);
SELECT public.set_subsidy_status(:'item_id'::uuid, 'pending', 1, 'accounting_received', NULL, NULL, false);
\echo PR2_STATUS_A_UPDATED_UNCOMMITTED
SELECT pg_catalog.pg_sleep(2);
COMMIT;
SQL
first_pid=$!

for _ in $(seq 1 100); do
  if rg -q 'PR2_STATUS_A_UPDATED_UNCOMMITTED' "$first_a_log"; then
    break
  fi
  if ! kill -0 "$first_pid" 2>/dev/null; then
    cat "$first_a_log" >&2
    echo "First status session exited before holding the updated row" >&2
    exit 1
  fi
  sleep 0.1
done
if ! rg -q 'PR2_STATUS_A_UPDATED_UNCOMMITTED' "$first_a_log"; then
  cat "$first_a_log" >&2
  echo "First status session did not reach its uncommitted update" >&2
  exit 1
fi

psql "$database_url" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$actor_id" -v item_id="$status_item_id" >"$first_b_log" 2>&1 <<'SQL'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', jsonb_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('pr2.item_id', :'item_id', true);
DO $$
DECLARE
  v_status public.subsidy_status;
  v_version integer;
BEGIN
  SELECT status, version INTO v_status, v_version
  FROM public.subsidy_items WHERE id = current_setting('pr2.item_id')::uuid;
  IF v_status <> 'pending' OR v_version <> 1 THEN
    RAISE EXCEPTION 'second session did not read the same initial state: %, %', v_status, v_version;
  END IF;
END;
$$;
DO $$
BEGIN
  BEGIN
    PERFORM public.set_subsidy_status(current_setting('pr2.item_id')::uuid, 'pending', 1, 'accounting_received', NULL, NULL, false);
    RAISE EXCEPTION 'expected stale status call to conflict';
  EXCEPTION WHEN SQLSTATE '55000' THEN
    IF SQLERRM <> 'subsidy_status_conflict' THEN
      RAISE;
    END IF;
    RAISE NOTICE 'second session received subsidy_status_conflict after waiting';
  END;
END;
$$;
COMMIT;
SQL
wait "$first_pid"

psql "$database_url" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$actor_id" -v item_id="$metadata_item_id" >"$metadata_log" 2>&1 <<'SQL' &
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', jsonb_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('pr2.item_id', :'item_id', true);
DO $$
DECLARE v_version integer;
BEGIN
  SELECT version INTO v_version FROM public.subsidy_items WHERE id = current_setting('pr2.item_id')::uuid;
  IF v_version <> 1 THEN RAISE EXCEPTION 'metadata session expected version one'; END IF;
END;
$$;
\echo PR2_METADATA_A_READ_VERSION_ONE
SELECT pg_catalog.pg_sleep(1);
UPDATE public.subsidy_items SET remarks = 'metadata edit wins the race'
WHERE id = current_setting('pr2.item_id')::uuid;
COMMIT;
SQL
metadata_pid=$!

for _ in $(seq 1 100); do
  if rg -q 'PR2_METADATA_A_READ_VERSION_ONE' "$metadata_log"; then
    break
  fi
  if ! kill -0 "$metadata_pid" 2>/dev/null; then
    cat "$metadata_log" >&2
    echo "Metadata session exited before reading version one" >&2
    exit 1
  fi
  sleep 0.1
done
if ! rg -q 'PR2_METADATA_A_READ_VERSION_ONE' "$metadata_log"; then
  cat "$metadata_log" >&2
  echo "Metadata session did not reach its version-one read" >&2
  exit 1
fi

psql "$database_url" -X -v ON_ERROR_STOP=1 \
  -v actor_id="$actor_id" -v item_id="$metadata_item_id" >"$second_status_log" 2>&1 <<'SQL'
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', jsonb_build_object('sub', :'actor_id', 'role', 'authenticated')::text, true);
SELECT set_config('pr2.item_id', :'item_id', true);
DO $$
DECLARE
  v_status public.subsidy_status;
  v_version integer;
BEGIN
  SELECT status, version INTO v_status, v_version
  FROM public.subsidy_items WHERE id = current_setting('pr2.item_id')::uuid;
  IF v_status <> 'pending' OR v_version <> 1 THEN
    RAISE EXCEPTION 'status session did not read the same initial state: %, %', v_status, v_version;
  END IF;
END;
$$;
SELECT pg_catalog.pg_sleep(1.5);
DO $$
BEGIN
  BEGIN
    PERFORM public.set_subsidy_status(current_setting('pr2.item_id')::uuid, 'pending', 1, 'accounting_received', NULL, NULL, false);
    RAISE EXCEPTION 'expected metadata-version conflict';
  EXCEPTION WHEN SQLSTATE '55000' THEN
    IF SQLERRM <> 'subsidy_status_conflict' THEN RAISE; END IF;
    RAISE NOTICE 'status execution conflicts with the committed metadata edit';
  END;
END;
$$;
COMMIT;
SQL
wait "$metadata_pid"

echo "Two-session status race: PASS"
echo "Metadata edit versus status execution: PASS"
echo "Logs: $first_a_log, $first_b_log, $metadata_log, $second_status_log"
