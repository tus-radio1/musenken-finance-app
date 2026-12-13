#!/usr/bin/env bash
# Two-session concurrency checks for the PR5 subsidy purchase RPCs.
# Spec: .claude/docs/plans/subsidy-pr5-spec.md section 7.2.
#
# Local database only. Session A performs its mutation, prints a barrier while
# its transaction is still open, sleeps and commits. Session B starts after the
# barrier, so it reads the same (pre-A) state a real client would have, calls
# an RPC that must wait on A's locks, and must then either succeed or fail with
# the expected 55000 key (or, for the Data API race of case 12, the 42501
# subsidy_purchase_rpc_required key; for the unlink cases of issue #215 B2, the
# P0002 subsidy_purchase_not_found key when the other session removed the
# links first). Any class-40 error (deadlock / serialization) makes
# psql exit non-zero and fails the run. The linked-ledger flag is enabled only
# for the run and restored to 'false' on exit.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if ! command -v psql >/dev/null 2>&1; then
  echo "psql is required for the two-session concurrency check" >&2
  exit 1
fi

status_json="$(supabase status --output json 2>/dev/null)"
database_url="$(python3 -c 'import json, sys; print(json.load(sys.stdin)["DB_URL"])' <<< "$status_json")"
if [[ "$database_url" != "postgresql://postgres:postgres@127.0.0.1:54322/postgres" ]]; then
  echo "Refusing non-local database URL: $database_url" >&2
  exit 1
fi

log_dir="$repo_root/.claude/logs/pr5"
mkdir -p "$log_dir"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"

pg() { psql "$database_url" -X -v ON_ERROR_STOP=1 "$@"; }
pg_value() { psql "$database_url" -X -At -v ON_ERROR_STOP=1 -c "$1"; }
new_uuid() { python3 -c 'import uuid; print(uuid.uuid4())'; }

fiscal_year="$(pg_value 'SELECT year FROM public.fiscal_years WHERE is_current IS TRUE ORDER BY year DESC LIMIT 1')"
if [[ -z "$fiscal_year" ]]; then
  echo "The local database has no current fiscal year" >&2
  exit 1
fi
purchase_date="$(pg_value "SELECT to_char(GREATEST(start_date, LEAST(end_date, current_date)), 'YYYY-MM-DD') FROM public.fiscal_years WHERE year = $fiscal_year")"
if [[ -z "$(pg_value "SELECT id FROM public.financial_accounts WHERE type = 'cash' AND is_active LIMIT 1")" ]]; then
  echo "The local database has no active cash wallet" >&2
  exit 1
fi

restore_flag() {
  pg_value "UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled'" >/dev/null || true
}
trap restore_flag EXIT
pg_value "UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled'" >/dev/null

applicant="$(new_uuid)"
acct_x="$(new_uuid)"
acct_y="$(new_uuid)"
group_id="$(new_uuid)"
declare -a items
for n in $(seq 1 27); do items[$n]="$(new_uuid)"; done

pg -q -v applicant="$applicant" -v acct_x="$acct_x" -v acct_y="$acct_y" \
  -v group_id="$group_id" -v fiscal_year="$fiscal_year" \
  -v items="$(IFS=,; echo "${items[*]}")" <<'SQL'
INSERT INTO auth.users (id, email) VALUES
  (:'applicant'::uuid, :'applicant' || '@pr5-concurrency.example.test'),
  (:'acct_x'::uuid, :'acct_x' || '@pr5-concurrency.example.test'),
  (:'acct_y'::uuid, :'acct_y' || '@pr5-concurrency.example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  (:'applicant'::uuid, 'PR5 concurrency applicant', :'applicant', 2),
  (:'acct_x'::uuid, 'PR5 concurrency 会計 X', :'acct_x', 2),
  (:'acct_y'::uuid, 'PR5 concurrency 会計 Y', :'acct_y', 2);
INSERT INTO public.accounting_groups (id, name, type)
VALUES (:'group_id'::uuid, 'PR5 concurrency ' || :'group_id', 'general');
INSERT INTO public.user_roles (user_id, role_id)
SELECT actor.id, (SELECT r.id FROM public.roles AS r WHERE r.name = '会計' ORDER BY r.id LIMIT 1)
FROM (VALUES (:'acct_x'::uuid), (:'acct_y'::uuid)) AS actor(id);
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, approved_amount, justification,
  status, ledger_mode
)
SELECT item.id::uuid, 'activity', 1, 'equipment', :'group_id'::uuid, :'applicant'::uuid,
  :fiscal_year, 'PR5 concurrency item ' || item.ordinality, 10000, 8000, 'concurrency check',
  -- Items 1-14 and 26-27 start at 審査通過; 15-25 (issue #215 cases) start at 受付済.
  CASE WHEN item.ordinality BETWEEN 15 AND 25 THEN 'accounting_received' ELSE 'approved' END::public.subsidy_status,
  'linked'
FROM unnest(string_to_array(:'items', ',')) WITH ORDINALITY AS item(id, ordinality);
SQL

# --- SQL builders ------------------------------------------------------------
sql_exp() {
  local ids=""
  for id in "$@"; do ids+="${ids:+,}'$id'"; done
  echo "(SELECT jsonb_agg(jsonb_build_object('id', si.id, 'status', si.status, 'version', si.version) ORDER BY si.id) FROM public.subsidy_items AS si WHERE si.id IN ($ids))"
}
sql_txv() { echo "(SELECT t.version FROM public.transactions AS t WHERE t.id = '$1')"; }
sql_alloc() { echo "jsonb_build_object('subsidy_item_id', '$1', 'allocated_amount', $2)"; }
sql_purchase() {
  echo "jsonb_build_object('date', '$purchase_date', 'amount', $1, 'accounting_group_id', '$group_id', 'description', '[支援金] concurrency', 'receipt_url', '$acct_x/pr5-$2.jpg')"
}
sql_create() { # tx_id amount allocs_sql exp_sql
  echo "SELECT public.record_subsidy_purchase('$1', $(sql_purchase "$2" "$1"), jsonb_build_array($3), $4)"
}

# A plain pending expense (no links) created by the applicant, with a receipt.
insert_plain_expense() { # tx_id amount
  pg -q -v tx="$1" -v amount="$2" -v applicant="$applicant" -v group_id="$group_id" \
    -v fiscal_year="$fiscal_year" -v purchase_date="$purchase_date" <<'SQL'
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by, receipt_url
)
SELECT :'tx'::uuid, :'purchase_date'::date, -(:amount)::integer, 'PR B1 concurrency plain expense',
  :'group_id'::uuid, :fiscal_year,
  (SELECT fa.id FROM public.financial_accounts AS fa
   WHERE fa.type = 'cash' AND fa.is_active ORDER BY fa.display_order, fa.id LIMIT 1),
  'expense', 'pending', :'applicant'::uuid, :'applicant' || '/prb1-' || :'tx' || '.jpg';
SQL
}
sql_link_existing() { # tx_id version allocs_sql exp_sql
  echo "SELECT public.link_existing_subsidy_purchase('$1', $2, jsonb_build_array($3), $4)"
}
sql_approve_direct() { # tx_id approver_id : the 会計 Data API approval of an unlinked expense
  echo "UPDATE public.transactions SET approval_status = 'approved', approved_by = '$2', approved_at = pg_catalog.now() WHERE id = '$1' RETURNING jsonb_build_object('replayed', false)"
}

session_preamble() {
  cat <<SQL
BEGIN;
SET LOCAL lock_timeout = '15s';
SET LOCAL statement_timeout = '30s';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', jsonb_build_object('sub', '$1', 'role', 'authenticated')::text, true);
SQL
}

# Runs one statement in its own committed session as the given actor.
call_as() {
  { session_preamble "$1"; echo "$2;"; echo "COMMIT;"; } | pg -q >/dev/null
}

# race NAME ACTOR_A CALL_A ACTOR_B CALL_B EXPECT_B
#   EXPECT_B: ok | replayed | <55000, 42501 or P0002 message key>
race() {
  local name="$1" actor_a="$2" call_a="$3" actor_b="$4" call_b="$5" expect_b="$6"
  local log_a="$log_dir/concurrency-$name-a-$stamp.log"
  local log_b="$log_dir/concurrency-$name-b-$stamp.log"

  {
    session_preamble "$actor_a"
    echo "$call_a;"
    echo "\\echo PR5_A_HOLDING_UNCOMMITTED"
    echo "SELECT pg_catalog.pg_sleep(1.5);"
    echo "COMMIT;"
  } | pg >"$log_a" 2>&1 &
  local pid_a=$!

  for _ in $(seq 1 150); do
    if grep -q 'PR5_A_HOLDING_UNCOMMITTED' "$log_a"; then break; fi
    if ! kill -0 "$pid_a" 2>/dev/null; then
      cat "$log_a" >&2
      echo "[$name] session A exited before reaching its barrier" >&2
      exit 1
    fi
    sleep 0.1
  done
  if ! grep -q 'PR5_A_HOLDING_UNCOMMITTED' "$log_a"; then
    cat "$log_a" >&2
    echo "[$name] session A did not reach its barrier" >&2
    exit 1
  fi

  {
    session_preamble "$actor_b"
    echo "SELECT set_config('pr5.call', \$pr5call\$${call_b}\$pr5call\$, true);"
    echo "SELECT set_config('pr5.expect', '$expect_b', true);"
    cat <<'SQL'
DO $$
DECLARE
  v_started timestamptz := pg_catalog.clock_timestamp();
  v_result jsonb;
  v_waited interval;
BEGIN
  BEGIN
    EXECUTE current_setting('pr5.call') INTO v_result;
    v_waited := pg_catalog.clock_timestamp() - v_started;
    IF current_setting('pr5.expect') = 'ok' AND (v_result ->> 'replayed') = 'false' THEN
      RAISE NOTICE 'PR5_B_OK waited %', v_waited;
    ELSIF current_setting('pr5.expect') = 'replayed' AND (v_result ->> 'replayed') = 'true' THEN
      RAISE NOTICE 'PR5_B_REPLAYED waited %', v_waited;
    ELSE
      RAISE EXCEPTION 'PR5_B_UNEXPECTED_SUCCESS %', v_result;
    END IF;
  EXCEPTION WHEN SQLSTATE '55000' OR SQLSTATE '42501' OR SQLSTATE 'P0002' THEN
    v_waited := pg_catalog.clock_timestamp() - v_started;
    IF SQLERRM <> current_setting('pr5.expect') THEN
      RAISE EXCEPTION 'PR5_B_UNEXPECTED_CONFLICT %', SQLERRM;
    END IF;
    RAISE NOTICE 'PR5_B_CONFLICT % waited %', SQLERRM, v_waited;
  END;
  IF v_waited < interval '0.5 seconds' THEN
    RAISE EXCEPTION 'PR5_B_DID_NOT_WAIT %', v_waited;
  END IF;
END;
$$;
COMMIT;
SQL
  } | pg >"$log_b" 2>&1 || { cat "$log_b" >&2; echo "[$name] session B failed" >&2; exit 1; }

  if ! wait "$pid_a"; then
    cat "$log_a" >&2
    echo "[$name] session A failed" >&2
    exit 1
  fi
  if grep -Eq '40P01|40001|deadlock|serializ' "$log_a" "$log_b"; then
    echo "[$name] class-40 failure observed" >&2
    exit 1
  fi
  echo "[$name] $(grep -oE 'PR5_B_[A-Z]+[^\"]*' "$log_b" | head -1)"
}

assert_sql() { # description, SQL returning t
  local result
  result="$(pg_value "$2")"
  if [[ "$result" != "t" ]]; then
    echo "ASSERTION FAILED: $1 (got '$result')" >&2
    exit 1
  fi
}

# --- 1. Same UUID simultaneous create: one create, one replay ----------------
tx1="$(new_uuid)"
call1="$(sql_create "$tx1" 3000 "$(sql_alloc "${items[1]}" 3000)" "$(sql_exp "${items[1]}")")"
race same-uuid "$acct_x" "$call1" "$acct_x" "$call1" replayed
assert_sql "case 1: one transaction, one semantic audit" \
  "SELECT (SELECT count(*) FROM public.transactions WHERE id = '$tx1') = 1
      AND (SELECT count(*) FROM public.audit_logs WHERE source = 'db_rpc' AND record_id = '$tx1') = 1
      AND (SELECT count(*) FROM public.subsidy_item_links WHERE transaction_id = '$tx1') = 1"

# --- 2. Same UUID, different payload: winner plus idempotency conflict -------
tx2="$(new_uuid)"
race same-uuid-diff "$acct_x" \
  "$(sql_create "$tx2" 3000 "$(sql_alloc "${items[2]}" 3000)" "$(sql_exp "${items[2]}")")" \
  "$acct_x" \
  "$(sql_create "$tx2" 3001 "$(sql_alloc "${items[2]}" 3000)" "$(sql_exp "${items[2]}")")" \
  subsidy_purchase_idempotency_conflict
assert_sql "case 2: the winner's amount persisted" \
  "SELECT amount = -3000 FROM public.transactions WHERE id = '$tx2'"

# --- 3. Two edits on one transaction: second waits, then conflicts -----------
race same-tx-edits "$acct_x" \
  "SELECT public.update_linked_purchase('$tx2', $(sql_txv "$tx2"), '{\"remarks\":\"A\"}', NULL, $(sql_exp "${items[2]}"), NULL)" \
  "$acct_x" \
  "SELECT public.update_linked_purchase('$tx2', $(sql_txv "$tx2"), '{\"remarks\":\"B\"}', NULL, $(sql_exp "${items[2]}"), NULL)" \
  subsidy_purchase_conflict
assert_sql "case 3: first edit kept" \
  "SELECT remarks = 'A' AND version = 2 FROM public.transactions WHERE id = '$tx2'"

# --- 4. Different transactions sharing one item: stale item expectation ------
tx4a="$(new_uuid)"; tx4b="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx4a" 2000 "$(sql_alloc "${items[3]}" 1000)" "$(sql_exp "${items[3]}")")"
call_as "$acct_x" "$(sql_create "$tx4b" 2000 "$(sql_alloc "${items[3]}" 1000)" "$(sql_exp "${items[3]}")")"
race shared-item "$acct_x" \
  "SELECT public.update_linked_purchase('$tx4a', 1, '{\"remarks\":\"A\"}', NULL, $(sql_exp "${items[3]}"), NULL)" \
  "$acct_x" \
  "SELECT public.update_linked_purchase('$tx4b', 1, '{\"remarks\":\"B\"}', NULL, $(sql_exp "${items[3]}"), NULL)" \
  subsidy_status_conflict
assert_sql "case 4: sibling unchanged, item bumped once per committed mutation" \
  "SELECT (SELECT remarks IS NULL AND version = 1 FROM public.transactions WHERE id = '$tx4b')
      AND (SELECT version = 4 FROM public.subsidy_items WHERE id = '${items[3]}')"

# --- 5. Shared items, reversed allocation input order: no deadlock -----------
tx5a="$(new_uuid)"; tx5b="$(new_uuid)"
race reversed-order "$acct_x" \
  "$(sql_create "$tx5a" 2000 "$(sql_alloc "${items[5]}" 1000), $(sql_alloc "${items[4]}" 1000)" "$(sql_exp "${items[4]}" "${items[5]}")")" \
  "$acct_x" \
  "$(sql_create "$tx5b" 2000 "$(sql_alloc "${items[4]}" 1000), $(sql_alloc "${items[5]}" 1000)" "$(sql_exp "${items[4]}" "${items[5]}")")" \
  subsidy_status_conflict
assert_sql "case 5: only the winner exists" \
  "SELECT (SELECT count(*) FROM public.transactions WHERE id = '$tx5b') = 0
      AND (SELECT count(*) FROM public.subsidy_item_links WHERE transaction_id = '$tx5a') = 2"

# --- 6a. Combined confirmation first, sibling purchase loses -----------------
tx6="$(new_uuid)"; tx6s="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx6" 10000 "$(sql_alloc "${items[6]}" 10000)" "$(sql_exp "${items[6]}")")"
race confirm-vs-sibling "$acct_y" \
  "SELECT public.decide_linked_purchase('$tx6', 1, 'approve', NULL, '[{\"subsidy_item_id\":\"${items[6]}\",\"partial_purchase_confirmed\":false}]', $(sql_exp "${items[6]}"), NULL)" \
  "$acct_x" \
  "$(sql_create "$tx6s" 500 "$(sql_alloc "${items[6]}" 500)" "$(sql_exp "${items[6]}")")" \
  subsidy_status_conflict
assert_sql "case 6a: receipt-confirmed item has no pending purchase" \
  "SELECT (SELECT status = 'receipt_received' FROM public.subsidy_items WHERE id = '${items[6]}')
      AND NOT EXISTS (SELECT 1 FROM public.subsidy_item_links AS l JOIN public.transactions AS t ON t.id = l.transaction_id
                      WHERE l.subsidy_item_id = '${items[6]}' AND t.approval_status = 'pending' AND t.deleted_at IS NULL)"

# --- 6b. Sibling purchase first, combined confirmation loses -----------------
tx6b="$(new_uuid)"; tx6bs="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx6b" 10000 "$(sql_alloc "${items[7]}" 10000)" "$(sql_exp "${items[7]}")")"
race sibling-vs-confirm "$acct_x" \
  "$(sql_create "$tx6bs" 500 "$(sql_alloc "${items[7]}" 500)" "$(sql_exp "${items[7]}")")" \
  "$acct_y" \
  "SELECT public.decide_linked_purchase('$tx6b', 1, 'approve', NULL, '[{\"subsidy_item_id\":\"${items[7]}\",\"partial_purchase_confirmed\":false}]', $(sql_exp "${items[7]}"), NULL)" \
  subsidy_status_conflict
assert_sql "case 6b: item stays approved, purchase stays pending" \
  "SELECT (SELECT status = 'approved' FROM public.subsidy_items WHERE id = '${items[7]}')
      AND (SELECT approval_status = 'pending' FROM public.transactions WHERE id = '$tx6b')"

# --- 7. Two allocation additions to one receipt that jointly exceed it -------
tx7="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx7" 10000 "$(sql_alloc "${items[8]}" 1000)" "$(sql_exp "${items[8]}")")"
race over-allocation "$acct_x" \
  "SELECT public.link_existing_subsidy_purchase('$tx7', 1, jsonb_build_array($(sql_alloc "${items[8]}" 1000), $(sql_alloc "${items[9]}" 6000)), $(sql_exp "${items[8]}" "${items[9]}"))" \
  "$acct_y" \
  "SELECT public.link_existing_subsidy_purchase('$tx7', 1, jsonb_build_array($(sql_alloc "${items[8]}" 1000), $(sql_alloc "${items[10]}" 6000)), $(sql_exp "${items[8]}" "${items[10]}"))" \
  subsidy_purchase_conflict
assert_sql "case 7: allocation total never exceeds the receipt" \
  "SELECT sum(allocated_amount) = 7000 FROM public.subsidy_item_links WHERE transaction_id = '$tx7'"

# --- 8. Amount reduction versus allocation increase --------------------------
race amount-vs-allocation "$acct_x" \
  "SELECT public.update_linked_purchase('$tx7', $(sql_txv "$tx7"), '{\"amount\":7000}', NULL, $(sql_exp "${items[8]}" "${items[9]}"), NULL)" \
  "$acct_x" \
  "SELECT public.update_linked_purchase('$tx7', $(sql_txv "$tx7"), '{}', jsonb_build_array($(sql_alloc "${items[8]}" 3000), $(sql_alloc "${items[9]}" 6000)), $(sql_exp "${items[8]}" "${items[9]}"), NULL)" \
  subsidy_purchase_conflict
assert_sql "case 8: cap holds after both sessions" \
  "SELECT (SELECT sum(allocated_amount) FROM public.subsidy_item_links WHERE transaction_id = '$tx7')
          <= (SELECT abs(amount) FROM public.transactions WHERE id = '$tx7')"

# --- 9. Delete versus combined confirmation ----------------------------------
tx9a="$(new_uuid)"; tx9b="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx9a" 6000 "$(sql_alloc "${items[11]}" 6000)" "$(sql_exp "${items[11]}")")"
call_as "$acct_x" "$(sql_create "$tx9b" 6000 "$(sql_alloc "${items[11]}" 6000)" "$(sql_exp "${items[11]}")")"
call_as "$acct_y" "SELECT public.decide_linked_purchase('$tx9b', 1, 'approve', NULL, '[]', $(sql_exp "${items[11]}"), NULL)"
race delete-vs-confirm "$acct_y" \
  "SELECT public.delete_linked_purchase('$tx9b', 2, $(sql_exp "${items[11]}"), '重複')" \
  "$acct_y" \
  "SELECT public.decide_linked_purchase('$tx9a', 1, 'approve', NULL, '[{\"subsidy_item_id\":\"${items[11]}\",\"partial_purchase_confirmed\":false}]', $(sql_exp "${items[11]}"), NULL)" \
  subsidy_status_conflict
assert_sql "case 9: no confirmation based on the deleted purchase" \
  "SELECT (SELECT status = 'approved' FROM public.subsidy_items WHERE id = '${items[11]}')
      AND (SELECT approval_status = 'pending' FROM public.transactions WHERE id = '$tx9a')"

# --- 10. Trusted direct maintenance versus RPC (transaction lock first) -------
tx10="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx10" 2000 "$(sql_alloc "${items[12]}" 2000)" "$(sql_exp "${items[12]}")")"
log_10a="$log_dir/concurrency-direct-maintenance-a-$stamp.log"
log_10b="$log_dir/concurrency-direct-maintenance-b-$stamp.log"
{
  echo "BEGIN;"
  echo "SET LOCAL lock_timeout = '15s';"
  echo "UPDATE public.transactions SET remarks = 'trusted maintenance' WHERE id = '$tx10';"
  echo "\\echo PR5_A_HOLDING_UNCOMMITTED"
  echo "SELECT pg_catalog.pg_sleep(1.5);"
  echo "COMMIT;"
} | pg >"$log_10a" 2>&1 &
pid_10=$!
for _ in $(seq 1 150); do
  grep -q 'PR5_A_HOLDING_UNCOMMITTED' "$log_10a" && break
  sleep 0.1
done
{
  session_preamble "$acct_x"
  cat <<SQL
DO \$\$
BEGIN
  PERFORM public.update_linked_purchase('$tx10', 1, '{"remarks":"rpc"}', NULL, $(sql_exp "${items[12]}"), NULL);
  RAISE EXCEPTION 'expected a version conflict after trusted maintenance';
EXCEPTION WHEN SQLSTATE '55000' THEN
  IF SQLERRM <> 'subsidy_purchase_conflict' THEN RAISE; END IF;
  RAISE NOTICE 'PR5_B_CONFLICT %', SQLERRM;
END;
\$\$;
COMMIT;
SQL
} | pg >"$log_10b" 2>&1 || { cat "$log_10b" >&2; echo "[direct-maintenance] session B failed" >&2; exit 1; }
wait "$pid_10" || { cat "$log_10a" >&2; exit 1; }
if grep -Eq '40P01|40001|deadlock' "$log_10a" "$log_10b"; then
  echo "[direct-maintenance] class-40 failure observed" >&2
  exit 1
fi
echo "[direct-maintenance] PR5_B_CONFLICT subsidy_purchase_conflict"

# --- 11. Item metadata writer versus purchase mutation ------------------------
tx11="$(new_uuid)"
race item-metadata "$acct_y" \
  "UPDATE public.subsidy_items SET remarks = 'metadata edit' WHERE id = '${items[13]}' RETURNING jsonb_build_object('replayed', false)" \
  "$acct_x" \
  "$(sql_create "$tx11" 1000 "$(sql_alloc "${items[13]}" 1000)" "$(sql_exp "${items[13]}")")" \
  subsidy_status_conflict
assert_sql "case 11: the stale purchase was not created" \
  "SELECT count(*) = 0 FROM public.transactions WHERE id = '$tx11'"

# --- 12-15. Issue #215: the applicant links their own pending expense -------
# 12. Applicant link first: 会計's Data API approval then sees the link.
tx12="$(new_uuid)"
insert_plain_expense "$tx12" 3000
race applicant-link-vs-approval "$applicant" \
  "$(sql_link_existing "$tx12" 1 "$(sql_alloc "${items[15]}" 3000)" "$(sql_exp "${items[15]}")")" \
  "$acct_y" "$(sql_approve_direct "$tx12" "$acct_y")" \
  subsidy_purchase_rpc_required
assert_sql "case 12: the expense is linked and still pending" \
  "SELECT (SELECT approval_status = 'pending' FROM public.transactions WHERE id = '$tx12')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_links WHERE transaction_id = '$tx12')"

# 13. 会計 approval first: the applicant's call carries the pre-approval version.
tx13="$(new_uuid)"
insert_plain_expense "$tx13" 3000
race approval-vs-applicant-link "$acct_y" "$(sql_approve_direct "$tx13" "$acct_y")" \
  "$applicant" \
  "$(sql_link_existing "$tx13" 1 "$(sql_alloc "${items[19]}" 3000)" "$(sql_exp "${items[19]}")")" \
  subsidy_purchase_conflict
assert_sql "case 13: approved, no link was created" \
  "SELECT (SELECT approval_status = 'approved' FROM public.transactions WHERE id = '$tx13')
      AND (SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx13')"

# 14a. Applicant link first, then 会計 rejects the 受付済 item with a stale view.
tx14a="$(new_uuid)"
insert_plain_expense "$tx14a" 3000
race applicant-link-vs-reject "$applicant" \
  "$(sql_link_existing "$tx14a" 1 "$(sql_alloc "${items[16]}" 3000)" "$(sql_exp "${items[16]}")")" \
  "$acct_y" \
  "SELECT public.set_subsidy_status('${items[16]}', 'accounting_received', 1, 'rejected', '却下', NULL, false)" \
  subsidy_status_conflict
assert_sql "case 14a: the item is still 受付済 and linked" \
  "SELECT (SELECT status = 'accounting_received' FROM public.subsidy_items WHERE id = '${items[16]}')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_links WHERE transaction_id = '$tx14a')"
# 14b. 会計 rejects first, then the applicant links with a stale item view.
tx14b="$(new_uuid)"
insert_plain_expense "$tx14b" 3000
race reject-vs-applicant-link "$acct_x" \
  "SELECT public.set_subsidy_status('${items[17]}', 'accounting_received', 1, 'rejected', '却下', NULL, false)" \
  "$applicant" \
  "$(sql_link_existing "$tx14b" 1 "$(sql_alloc "${items[17]}" 3000)" "$(sql_exp "${items[17]}")")" \
  subsidy_status_conflict
assert_sql "case 14b: the item is 却下 and nothing was linked" \
  "SELECT (SELECT status = 'rejected' FROM public.subsidy_items WHERE id = '${items[17]}')
      AND (SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx14b')"

# 15. Applicant link versus 会計 link on the same expense.
tx15="$(new_uuid)"
insert_plain_expense "$tx15" 3000
race applicant-link-vs-accounting-link "$applicant" \
  "$(sql_link_existing "$tx15" 1 "$(sql_alloc "${items[18]}" 3000)" "$(sql_exp "${items[18]}")")" \
  "$acct_y" \
  "$(sql_link_existing "$tx15" 1 "$(sql_alloc "${items[18]}" 1000)" "$(sql_exp "${items[18]}")")" \
  subsidy_purchase_conflict
assert_sql "case 15: the applicant's breakdown stands" \
  "SELECT (SELECT sum(allocated_amount) = 3000 FROM public.subsidy_item_links WHERE transaction_id = '$tx15')"

# --- 16-18. Issue #215 B2: unlink_subsidy_purchase ----------------------------
sql_unlink() { # tx_id version exp_sql reason_sql
  echo "SELECT public.unlink_subsidy_purchase('$1', $2, $3, $4)"
}
sql_approve_linked() { # tx_id version exp_sql
  echo "SELECT public.decide_linked_purchase('$1', $2, 'approve', NULL, '[]', $3, NULL)"
}
item_version() { pg_value "SELECT version FROM public.subsidy_items WHERE id = '$1'"; }

# 16a. Unlink first: the approval based on the old version finds no purchase.
tx16a="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx16a" 3000 "$(sql_alloc "${items[20]}" 3000)" "$(sql_exp "${items[20]}")")"
race unlink-vs-approve "$acct_x" \
  "$(sql_unlink "$tx16a" 1 "$(sql_exp "${items[20]}")" NULL)" \
  "$acct_y" "$(sql_approve_linked "$tx16a" 1 "$(sql_exp "${items[20]}")")" \
  subsidy_purchase_not_found
assert_sql "case 16a: unlinked and still pending" \
  "SELECT (SELECT approval_status = 'pending' AND version = 2 FROM public.transactions WHERE id = '$tx16a')
      AND (SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx16a')"

# 16b. Approval first: the unlink prepared against the pending version loses.
tx16b="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx16b" 3000 "$(sql_alloc "${items[21]}" 3000)" "$(sql_exp "${items[21]}")")"
race approve-vs-unlink "$acct_y" "$(sql_approve_linked "$tx16b" 1 "$(sql_exp "${items[21]}")")" \
  "$acct_x" "$(sql_unlink "$tx16b" 1 "$(sql_exp "${items[21]}")" NULL)" \
  subsidy_purchase_conflict
assert_sql "case 16b: approved and still linked" \
  "SELECT (SELECT approval_status = 'approved' FROM public.transactions WHERE id = '$tx16b')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_links WHERE transaction_id = '$tx16b')"

# 17a. Unlink first versus a link written against the old version.
tx17a="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx17a" 3000 "$(sql_alloc "${items[22]}" 3000)" "$(sql_exp "${items[22]}")")"
race unlink-vs-link "$acct_x" \
  "$(sql_unlink "$tx17a" 1 "$(sql_exp "${items[22]}")" NULL)" \
  "$acct_y" \
  "$(sql_link_existing "$tx17a" 1 "$(sql_alloc "${items[22]}" 2500)" "$(sql_exp "${items[22]}")")" \
  subsidy_purchase_conflict
assert_sql "case 17a: the unlink won and nothing was re-linked" \
  "SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx17a'"

# 17b. Edit first versus an unlink prepared against the old version.
tx17b="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx17b" 3000 "$(sql_alloc "${items[23]}" 3000)" "$(sql_exp "${items[23]}")")"
race update-vs-unlink "$acct_x" \
  "SELECT public.update_linked_purchase('$tx17b', 1, '{\"remarks\":\"edited\"}', NULL, $(sql_exp "${items[23]}"), NULL)" \
  "$acct_y" "$(sql_unlink "$tx17b" 1 "$(sql_exp "${items[23]}")" NULL)" \
  subsidy_purchase_conflict
assert_sql "case 17b: the edit stands and the link remains" \
  "SELECT (SELECT remarks = 'edited' FROM public.transactions WHERE id = '$tx17b')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_links WHERE transaction_id = '$tx17b')"

# 17c. Unlink first versus an edit prepared against the old version.
tx17c="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx17c" 3000 "$(sql_alloc "${items[24]}" 3000)" "$(sql_exp "${items[24]}")")"
race unlink-vs-update "$acct_y" \
  "$(sql_unlink "$tx17c" 1 "$(sql_exp "${items[24]}")" NULL)" \
  "$acct_x" \
  "SELECT public.update_linked_purchase('$tx17c', 1, '{\"remarks\":\"late\"}', NULL, $(sql_exp "${items[24]}"), NULL)" \
  subsidy_purchase_not_found
assert_sql "case 17c: unlinked and the late edit did not apply" \
  "SELECT (SELECT remarks IS NULL FROM public.transactions WHERE id = '$tx17c')
      AND (SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx17c')"

# 18a. Unlink first versus a 却下 recorded against the old item state.
tx18a="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx18a" 3000 "$(sql_alloc "${items[25]}" 3000)" "$(sql_exp "${items[25]}")")"
ver18a="$(item_version "${items[25]}")"
race unlink-vs-reject "$acct_x" \
  "$(sql_unlink "$tx18a" 1 "$(sql_exp "${items[25]}")" NULL)" \
  "$acct_y" \
  "SELECT public.set_subsidy_status('${items[25]}', 'accounting_received', $ver18a, 'rejected', '却下', NULL, false)" \
  subsidy_status_conflict
assert_sql "case 18a: unlinked and the item is still 受付済" \
  "SELECT (SELECT status = 'accounting_received' FROM public.subsidy_items WHERE id = '${items[25]}')
      AND (SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx18a')"

# 18b. 却下 first versus an unlink prepared against the old item state.
tx18b="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx18b" 3000 "$(sql_alloc "${items[19]}" 3000)" "$(sql_exp "${items[19]}")")"
ver18b="$(item_version "${items[19]}")"
race reject-vs-unlink "$acct_y" \
  "SELECT public.set_subsidy_status('${items[19]}', 'accounting_received', $ver18b, 'rejected', '却下', NULL, false)" \
  "$acct_x" "$(sql_unlink "$tx18b" 1 "$(sql_exp "${items[19]}")" NULL)" \
  subsidy_status_conflict
assert_sql "case 18b: the item is 却下 and the link remains" \
  "SELECT (SELECT status = 'rejected' FROM public.subsidy_items WHERE id = '${items[19]}')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_links WHERE transaction_id = '$tx18b')"

# 18c. 審査通過 -> 領収書受領済 counts the confirmed purchase as evidence, so it
# must never commit on top of an unlink that removed that purchase (and vice versa).
# Unlink first: the status change finds the link set changed.
tx18c="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx18c" 10000 "$(sql_alloc "${items[26]}" 10000)" "$(sql_exp "${items[26]}")")"
call_as "$acct_y" "$(sql_approve_linked "$tx18c" 1 "$(sql_exp "${items[26]}")")"
ver18c="$(item_version "${items[26]}")"
race unlink-vs-receipt-confirm "$acct_x" \
  "$(sql_unlink "$tx18c" 2 "$(sql_exp "${items[26]}")" "'重複のため'")" \
  "$acct_y" \
  "SELECT public.set_subsidy_status('${items[26]}', 'approved', $ver18c, 'receipt_received', NULL, NULL, false)" \
  subsidy_status_conflict
assert_sql "case 18c: unlinked, approval kept, the item did not reach 領収書受領済" \
  "SELECT (SELECT status = 'approved' FROM public.subsidy_items WHERE id = '${items[26]}')
      AND (SELECT approval_status = 'approved' FROM public.transactions WHERE id = '$tx18c')
      AND (SELECT count(*) = 0 FROM public.subsidy_item_links WHERE transaction_id = '$tx18c')"

# 18d. Status change first: the unlink prepared against the old item state loses.
tx18d="$(new_uuid)"
call_as "$acct_x" "$(sql_create "$tx18d" 10000 "$(sql_alloc "${items[27]}" 10000)" "$(sql_exp "${items[27]}")")"
call_as "$acct_y" "$(sql_approve_linked "$tx18d" 1 "$(sql_exp "${items[27]}")")"
ver18d="$(item_version "${items[27]}")"
race receipt-confirm-vs-unlink "$acct_y" \
  "SELECT public.set_subsidy_status('${items[27]}', 'approved', $ver18d, 'receipt_received', NULL, NULL, false)" \
  "$acct_x" "$(sql_unlink "$tx18d" 2 "$(sql_exp "${items[27]}")" "'重複のため'")" \
  subsidy_status_conflict
assert_sql "case 18d: the item is 領収書受領済 and the confirmed purchase is still linked" \
  "SELECT (SELECT status = 'receipt_received' FROM public.subsidy_items WHERE id = '${items[27]}')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_links WHERE transaction_id = '$tx18d')"

echo "Subsidy purchase concurrency: PASS (24 two-session cases; the audit failure and retry case is covered by pgTAP)"
echo "Logs: $log_dir/concurrency-*-$stamp.log"
