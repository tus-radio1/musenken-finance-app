#!/usr/bin/env bash
# Two-session concurrency checks for the PR6 linked subsidy lifecycle
# (set_subsidy_status on linked items, filing, correct_linked_purchase_allocation,
# receipt cleanup, and the PR6c item-content guard).
# Spec: .claude/docs/plans/subsidy-pr6-spec.md section 9.2.
#
# Local database only. Every case has two phases:
#   (i)  race:  session A mutates, prints a barrier while its transaction is
#        still open, sleeps and commits. Session B starts after the barrier
#        with the same pre-state expectations, must wait on A's locks and then
#        either succeed or fail with the expected key. A class-40 error
#        (deadlock / serialization) anywhere fails the run.
#   (ii) retry: the loser re-reads the current versions and retries; the
#        retry outcome is asserted separately.
# Case 9 (manager group change vs filing) checks the PR6c guard: a Data API
# change of a guarded column waits for the lifecycle RPC's item lock and is
# then refused before the deferred PR4 I4 check could lock any transaction
# (subsidy_item_linked_content_locked, or subsidy_item_filing_locked once the
# item is filed: the freeze guard runs first). Expressions that start with "UPDATE " run
# as statements (the row count is the result). The linked-ledger flag is
# enabled only for the run (purchase creation and new links need it) and
# restored to 'false' on exit.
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

log_dir="$repo_root/.claude/logs/pr6"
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
wallet_id="$(pg_value "SELECT id FROM public.financial_accounts WHERE type = 'cash' AND is_active ORDER BY display_order, id LIMIT 1")"
if [[ -z "$wallet_id" ]]; then
  echo "The local database has no active cash wallet" >&2
  exit 1
fi

restore_flag() {
  pg_value "UPDATE public.system_config SET value = 'false' WHERE key = 'subsidy_linked_ledger_enabled'" >/dev/null || true
}
trap restore_flag EXIT
pg_value "UPDATE public.system_config SET value = 'true' WHERE key = 'subsidy_linked_ledger_enabled'" >/dev/null

# --- Actors and group ---------------------------------------------------------
applicant="$(new_uuid)"; acct_x="$(new_uuid)"; acct_y="$(new_uuid)"; admin="$(new_uuid)"
group_id="$(new_uuid)"
pg -q -v applicant="$applicant" -v acct_x="$acct_x" -v acct_y="$acct_y" -v admin="$admin" \
  -v group_id="$group_id" <<'SQL'
INSERT INTO auth.users (id, email) VALUES
  (:'applicant'::uuid, :'applicant' || '@pr6-concurrency.example.test'),
  (:'acct_x'::uuid, :'acct_x' || '@pr6-concurrency.example.test'),
  (:'acct_y'::uuid, :'acct_y' || '@pr6-concurrency.example.test'),
  (:'admin'::uuid, :'admin' || '@pr6-concurrency.example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  (:'applicant'::uuid, 'PR6 concurrency applicant', :'applicant', 2),
  (:'acct_x'::uuid, 'PR6 concurrency 会計 X', :'acct_x', 2),
  (:'acct_y'::uuid, 'PR6 concurrency 会計 Y', :'acct_y', 2),
  (:'admin'::uuid, 'PR6 concurrency admin', :'admin', 2);
INSERT INTO public.accounting_groups (id, name, type)
VALUES (:'group_id'::uuid, 'PR6 concurrency ' || :'group_id', 'general');
INSERT INTO public.user_roles (user_id, role_id)
SELECT actor.id, (SELECT r.id FROM public.roles AS r WHERE r.name = '会計' ORDER BY r.id LIMIT 1)
FROM (VALUES (:'acct_x'::uuid), (:'acct_y'::uuid)) AS actor(id);
INSERT INTO public.user_roles (user_id, role_id)
SELECT :'admin'::uuid, (SELECT r.id FROM public.roles AS r WHERE r.type = 'admin' ORDER BY r.id LIMIT 1);
SQL

# --- Fixture builders (trusted SQL; each call is its own transaction) --------
mk_item() { # id status
  pg_value "INSERT INTO public.subsidy_items (id, category, term, expense_type, accounting_group_id,
      applicant_id, fiscal_year_id, name, requested_amount, approved_amount, justification, status, ledger_mode)
    VALUES ('$1', 'activity', 1, 'equipment', '$group_id', '$applicant', $fiscal_year,
      'PR6 concurrency $1', 10000, 8000, 'concurrency', '$2', 'linked')" >/dev/null
  echo "$1"
}
mk_tx() { # id amount approval_status   (expense created by the applicant)
  local approver="NULL" approved_at="NULL"
  if [[ "$3" != "pending" ]]; then approver="'$acct_y'"; approved_at="now()"; fi
  pg_value "INSERT INTO public.transactions (id, date, amount, description, accounting_group_id, fiscal_year_id,
      financial_account_id, transaction_kind, approval_status, created_by, approved_by, approved_at, receipt_url)
    VALUES ('$1', '$purchase_date', -$2, '[支援金] PR6 concurrency', '$group_id', $fiscal_year, '$wallet_id',
      'expense', '$3', '$applicant', $approver, $approved_at, '$applicant/pr6-$1.jpg')" >/dev/null
  echo "$1"
}
mk_link() { # item tx amount
  pg_value "INSERT INTO public.subsidy_item_links (subsidy_item_id, transaction_id, role, allocated_amount, created_by)
    VALUES ('$1', '$2', 'purchase', $3, '$acct_y')" >/dev/null
}

# --- SQL builders --------------------------------------------------------------
item_v() { pg_value "SELECT version FROM public.subsidy_items WHERE id = '$1'"; }
item_s() { pg_value "SELECT status FROM public.subsidy_items WHERE id = '$1'"; }
tx_v() { pg_value "SELECT version FROM public.transactions WHERE id = '$1'"; }
exp_now() { # literal expectation of the given items as they are now
  local ids=""
  for id in "$@"; do ids+="${ids:+,}'$id'"; done
  pg_value "SELECT jsonb_agg(jsonb_build_object('id', id, 'status', status, 'version', version) ORDER BY id)::text
            FROM public.subsidy_items WHERE id IN ($ids)"
}
st_call() { # item to reason partial  (literal current status/version)
  echo "public.set_subsidy_status('$1', '$(item_s "$1")', $(item_v "$1"), '$2', $3, NULL, false, $4)"
}
alloc() { echo "jsonb_build_object('subsidy_item_id', '$1', 'allocated_amount', $2)"; }

session_preamble() { # actor (or 'service_role')
  echo "BEGIN;"
  echo "SET LOCAL lock_timeout = '15s';"
  echo "SET LOCAL statement_timeout = '30s';"
  if [[ "$1" == "service_role" ]]; then
    echo "SET LOCAL ROLE service_role;"
  else
    echo "SET LOCAL ROLE authenticated;"
    echo "SELECT set_config('request.jwt.claims', jsonb_build_object('sub', '$1', 'role', 'authenticated')::text, true);"
  fi
}

# DO block: run the expression, compare the outcome with EXPECT
# ('ok' or an error message key). MIN_WAIT is the minimal wait in seconds.
outcome_block() { # expr expect min_wait tag
  cat <<SQL
SELECT set_config('pr6.expr', \$pr6expr\$$1\$pr6expr\$, true);
SELECT set_config('pr6.expect', '$2', true);
SELECT set_config('pr6.min_wait', '$3', true);
DO \$\$
DECLARE
  v_started timestamptz := pg_catalog.clock_timestamp();
  v_result jsonb;
  v_rows bigint;
  v_waited interval;
BEGIN
  BEGIN
    IF current_setting('pr6.expr') LIKE 'UPDATE %' THEN
      EXECUTE current_setting('pr6.expr');
      GET DIAGNOSTICS v_rows = ROW_COUNT;
      v_result := pg_catalog.to_jsonb(v_rows);
    ELSE
      EXECUTE 'SELECT to_jsonb(' || current_setting('pr6.expr') || ')' INTO v_result;
    END IF;
    v_waited := pg_catalog.clock_timestamp() - v_started;
    IF current_setting('pr6.expect') <> 'ok' THEN
      RAISE EXCEPTION 'PR6_$4_UNEXPECTED_SUCCESS %', v_result;
    END IF;
    RAISE NOTICE 'PR6_$4_OK waited % result %', v_waited, pg_catalog.left(v_result::text, 160);
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE LIKE '40%' THEN
      RAISE EXCEPTION 'PR6_$4_CLASS40 % %', SQLSTATE, SQLERRM;
    END IF;
    IF SQLERRM LIKE 'PR6_%' THEN RAISE; END IF;
    v_waited := pg_catalog.clock_timestamp() - v_started;
    IF SQLERRM <> current_setting('pr6.expect') THEN
      RAISE EXCEPTION 'PR6_$4_UNEXPECTED_ERROR % %', SQLSTATE, SQLERRM;
    END IF;
    RAISE NOTICE 'PR6_$4_ERROR % % waited %', SQLSTATE, SQLERRM, v_waited;
  END;
  IF v_waited < (current_setting('pr6.min_wait') || ' seconds')::interval THEN
    RAISE EXCEPTION 'PR6_$4_DID_NOT_WAIT %', v_waited;
  END IF;
END;
\$\$;
COMMIT;
SQL
}

# race NAME ACTOR_A EXPR_A ACTOR_B EXPR_B EXPECT_B
race() {
  local name="$1" actor_a="$2" expr_a="$3" actor_b="$4" expr_b="$5" expect_b="$6"
  local log_a="$log_dir/lifecycle-$name-a-$stamp.log"
  local log_b="$log_dir/lifecycle-$name-b-$stamp.log"
  {
    session_preamble "$actor_a"
    if [[ "$expr_a" == UPDATE\ * ]]; then echo "$expr_a;"; else echo "SELECT to_jsonb($expr_a);"; fi
    echo "\\echo PR6_A_HOLDING_UNCOMMITTED"
    echo "SELECT pg_catalog.pg_sleep(1.5);"
    echo "COMMIT;"
  } | pg >"$log_a" 2>&1 &
  local pid_a=$!
  for _ in $(seq 1 150); do
    if grep -q 'PR6_A_HOLDING_UNCOMMITTED' "$log_a"; then break; fi
    if ! kill -0 "$pid_a" 2>/dev/null; then
      cat "$log_a" >&2; echo "[$name] session A exited before its barrier" >&2; exit 1
    fi
    sleep 0.1
  done
  grep -q 'PR6_A_HOLDING_UNCOMMITTED' "$log_a" || { cat "$log_a" >&2; echo "[$name] no barrier" >&2; exit 1; }

  { session_preamble "$actor_b"; outcome_block "$expr_b" "$expect_b" 0.5 B; } \
    | pg >"$log_b" 2>&1 || { cat "$log_b" >&2; echo "[$name] session B failed" >&2; exit 1; }
  wait "$pid_a" || { cat "$log_a" >&2; echo "[$name] session A failed" >&2; exit 1; }
  if grep -Eq '40P01|40001|deadlock|serializ' "$log_a" "$log_b"; then
    echo "[$name] class-40 failure observed" >&2; exit 1
  fi
  echo "[$name] (i) race: $(grep -oE 'PR6_B_(OK|ERROR) [^ ]+( [^ ]+)?' "$log_b" | head -1)"
}

# retry NAME ACTOR EXPR EXPECT  (single session, fresh expectations)
retry() {
  local name="$1" log="$log_dir/lifecycle-$1-retry-$stamp.log"
  { session_preamble "$2"; outcome_block "$3" "$4" 0 R; } \
    | pg >"$log" 2>&1 || { cat "$log" >&2; echo "[$name] retry failed" >&2; exit 1; }
  echo "[$name] (ii) retry: $(grep -oE 'PR6_R_(OK|ERROR) [^ ]+( [^ ]+)?' "$log" | head -1)"
}

assert_sql() { # description, SQL returning t
  local result
  result="$(pg_value "$2")"
  if [[ "$result" != "t" ]]; then
    echo "ASSERTION FAILED: $1 (got '$result')" >&2
    exit 1
  fi
}

# Count class-40 failures in every log of this run at the end.
final_class40_check() {
  if grep -El '40P01|40001|deadlock detected|could not serialize' "$log_dir"/lifecycle-*-"$stamp".log >/dev/null 2>&1; then
    echo "class-40 failure observed in $(grep -El '40P01|40001|deadlock detected|could not serialize' "$log_dir"/lifecycle-*-"$stamp".log)" >&2
    exit 1
  fi
}

# --- 1. Two status changes on one linked item --------------------------------
i1="$(mk_item "$(new_uuid)" approved)"; t1="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i1" "$t1" 10000
race status-x2 "$acct_x" "$(st_call "$i1" receipt_received NULL NULL)" \
  "$acct_y" "$(st_call "$i1" unexecuted "'未執行'" NULL)" subsidy_status_conflict
retry status-x2 "$acct_y" "$(st_call "$i1" unexecuted "'未執行'" NULL)" ok
assert_sql "case 1: C then U, two version bumps, two RPC audits" \
  "SELECT (SELECT status = 'unexecuted' AND version = 3 FROM public.subsidy_items WHERE id = '$i1')
      AND (SELECT count(*) = 2 FROM public.audit_logs WHERE record_id = '$i1' AND source = 'db_rpc')"

# --- 2a. V -> C first, purchase creation loses ---------------------------------
i2a="$(mk_item "$(new_uuid)" approved)"; t2a="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i2a" "$t2a" 10000
n2a="$(new_uuid)"
purchase_expr() { # tx item amount expectation
  echo "public.record_subsidy_purchase('$1', jsonb_build_object('date', '$purchase_date', 'amount', $3,
    'accounting_group_id', '$group_id', 'description', '[支援金] concurrency', 'receipt_url', '$acct_y/pr6-$1.jpg'),
    jsonb_build_array($(alloc "$2" "$3")), '$4'::jsonb)"
}
exp2a="$(exp_now "$i2a")"
race confirm-vs-purchase "$acct_x" "$(st_call "$i2a" receipt_received NULL NULL)" \
  "$acct_y" "$(purchase_expr "$n2a" "$i2a" 500 "$exp2a")" subsidy_status_conflict
retry confirm-vs-purchase "$acct_y" "$(purchase_expr "$n2a" "$i2a" 500 "$(exp_now "$i2a")")" \
  subsidy_transition_consult_required
assert_sql "case 2a: item is receipt_received and has no pending purchase" \
  "SELECT (SELECT status = 'receipt_received' FROM public.subsidy_items WHERE id = '$i2a')
      AND NOT EXISTS (SELECT 1 FROM public.transactions WHERE id = '$n2a')"

# --- 2b. Purchase creation first, V -> C loses ---------------------------------
i2b="$(mk_item "$(new_uuid)" approved)"; t2b="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i2b" "$t2b" 10000
n2b="$(new_uuid)"
race purchase-vs-confirm "$acct_y" "$(purchase_expr "$n2b" "$i2b" 500 "$(exp_now "$i2b")")" \
  "$acct_x" "$(st_call "$i2b" receipt_received NULL NULL)" subsidy_status_conflict
retry purchase-vs-confirm "$acct_x" "$(st_call "$i2b" receipt_received NULL NULL)" \
  subsidy_purchase_confirmation_incomplete
assert_sql "case 2b: item stays approved with the new pending purchase" \
  "SELECT (SELECT status = 'approved' FROM public.subsidy_items WHERE id = '$i2b')
      AND (SELECT approval_status = 'pending' FROM public.transactions WHERE id = '$n2b')"

# --- 3a. Filing first, refund loses then succeeds -----------------------------
i3a="$(mk_item "$(new_uuid)" receipt_received)"; t3a="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i3a" "$t3a" 10000
refund_expr() { # tx item expectation
  echo "public.decide_linked_purchase('$1', $(tx_v "$1"), 'refund', NULL, '[]'::jsonb, '$3'::jsonb, NULL)"
}
race filing-vs-refund "$acct_x" "$(st_call "$i3a" receipt_submitted "'提出'" NULL)" \
  "$acct_x" "$(refund_expr "$t3a" "$i3a" "$(exp_now "$i3a")")" subsidy_status_conflict
retry filing-vs-refund "$acct_x" "$(refund_expr "$t3a" "$i3a" "$(exp_now "$i3a")")" ok
assert_sql "case 3a: filed with the approved state, refund allowed after the lock" \
  "SELECT (SELECT filing_locked AND status = 'receipt_submitted' FROM public.subsidy_items WHERE id = '$i3a')
      AND (SELECT snapshot -> 'purchases' -> 0 ->> 'approval_status' = 'approved'
           FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i3a')
      AND (SELECT approval_status = 'refunded' FROM public.transactions WHERE id = '$t3a')"

# --- 3b. Refund first, filing loses then succeeds -----------------------------
i3b="$(mk_item "$(new_uuid)" receipt_received)"; t3b="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i3b" "$t3b" 10000
race refund-vs-filing "$acct_x" "$(refund_expr "$t3b" "$i3b" "$(exp_now "$i3b")")" \
  "$acct_y" "$(st_call "$i3b" receipt_submitted "'提出'" NULL)" subsidy_status_conflict
retry refund-vs-filing "$acct_y" "$(st_call "$i3b" receipt_submitted "'提出'" NULL)" ok
assert_sql "case 3b: snapshot reflects the refunded state at filing time" \
  "SELECT (SELECT snapshot -> 'purchases' -> 0 ->> 'approval_status' = 'refunded'
           FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i3b')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i3b')"

# --- 4a. Filing (V -> S) first, correction loses then is locked ---------------
correct_expr() { # tx allocations_sql expectation
  echo "public.correct_linked_purchase_allocation('$1', $(tx_v "$1"), $2, '$3'::jsonb, '訂正', false)"
}
i4a="$(mk_item "$(new_uuid)" approved)"; t4a="$(mk_tx "$(new_uuid)" 10000 refunded)"; mk_link "$i4a" "$t4a" 10000
race filing-vs-correction "$acct_x" "$(st_call "$i4a" receipt_submitted "'提出'" NULL)" \
  "$admin" "$(correct_expr "$t4a" "'[]'::jsonb" "$(exp_now "$i4a")")" subsidy_status_conflict
retry filing-vs-correction "$admin" "$(correct_expr "$t4a" "'[]'::jsonb" "$(exp_now "$i4a")")" subsidy_purchase_locked
assert_sql "case 4a: filed item keeps its link" \
  "SELECT (SELECT filing_locked FROM public.subsidy_items WHERE id = '$i4a')
      AND EXISTS (SELECT 1 FROM public.subsidy_item_links WHERE transaction_id = '$t4a')"

# --- 4b. Correction first, filing loses then sees the new evidence ------------
i4b="$(mk_item "$(new_uuid)" approved)"; t4b="$(mk_tx "$(new_uuid)" 10000 refunded)"; mk_link "$i4b" "$t4b" 10000
race correction-vs-filing "$admin" "$(correct_expr "$t4b" "'[]'::jsonb" "$(exp_now "$i4b")")" \
  "$acct_x" "$(st_call "$i4b" receipt_submitted "'提出'" NULL)" subsidy_status_conflict
retry correction-vs-filing "$acct_x" "$(st_call "$i4b" receipt_submitted "'提出'" NULL)" \
  subsidy_transition_consult_required
assert_sql "case 4b: unlinked item was not filed" \
  "SELECT (SELECT NOT filing_locked AND status = 'approved' FROM public.subsidy_items WHERE id = '$i4b')
      AND NOT EXISTS (SELECT 1 FROM public.subsidy_item_links WHERE transaction_id = '$t4b')"

# --- 5a. New link first, filing loses then sees the new evidence -------------
link_expr() { # tx allocations_sql expectation
  echo "public.link_existing_subsidy_purchase('$1', $(tx_v "$1"), $2, '$3'::jsonb)"
}
i5a="$(mk_item "$(new_uuid)" approved)"; t5a="$(mk_tx "$(new_uuid)" 6000 approved)"; mk_link "$i5a" "$t5a" 6000
n5a="$(mk_tx "$(new_uuid)" 4000 approved)"
race link-vs-filing "$acct_x" "$(link_expr "$n5a" "jsonb_build_array($(alloc "$i5a" 4000))" "$(exp_now "$i5a")")" \
  "$acct_y" "$(st_call "$i5a" receipt_submitted "'提出'" true)" subsidy_status_conflict
retry link-vs-filing "$acct_y" "$(st_call "$i5a" receipt_submitted "'提出'" NULL)" ok
assert_sql "case 5a: the filing snapshot contains both purchases" \
  "SELECT (SELECT jsonb_array_length(snapshot -> 'purchases') = 2
              AND (snapshot -> 'totals' ->> 'confirmed_purchase_total')::integer = 10000
           FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i5a')"

# --- 5b. Filing first, new link loses then is locked -------------------------
i5b="$(mk_item "$(new_uuid)" approved)"; t5b="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i5b" "$t5b" 10000
n5b="$(mk_tx "$(new_uuid)" 4000 approved)"
race filing-vs-link "$acct_y" "$(st_call "$i5b" receipt_submitted "'提出'" NULL)" \
  "$acct_x" "$(link_expr "$n5b" "jsonb_build_array($(alloc "$i5b" 4000))" "$(exp_now "$i5b")")" subsidy_status_conflict
retry filing-vs-link "$acct_x" "$(link_expr "$n5b" "jsonb_build_array($(alloc "$i5b" 4000))" "$(exp_now "$i5b")")" \
  subsidy_purchase_locked
assert_sql "case 5b: no link was added to the filed item" \
  "SELECT NOT EXISTS (SELECT 1 FROM public.subsidy_item_links WHERE transaction_id = '$n5b')"

# --- 6. Two corrections on one transaction ------------------------------------
i6a="$(mk_item "$(new_uuid)" approved)"; i6b="$(mk_item "$(new_uuid)" approved)"
t6="$(mk_tx "$(new_uuid)" 5000 refunded)"; mk_link "$i6a" "$t6" 3000; mk_link "$i6b" "$t6" 2000
exp6="$(exp_now "$i6a" "$i6b")"
race correction-x2 "$admin" "$(correct_expr "$t6" "jsonb_build_array($(alloc "$i6a" 3000))" "$exp6")" \
  "$admin" "$(correct_expr "$t6" "jsonb_build_array($(alloc "$i6b" 2000))" "$exp6")" subsidy_purchase_conflict
retry correction-x2 "$admin" "$(correct_expr "$t6" "jsonb_build_array($(alloc "$i6b" 2000))" "$(exp_now "$i6a" "$i6b")")" ok
assert_sql "case 6: second correction applied on the new version" \
  "SELECT (SELECT version = 3 FROM public.transactions WHERE id = '$t6')
      AND (SELECT count(*) = 1 AND min(subsidy_item_id::text) = '$i6b' FROM public.subsidy_item_links WHERE transaction_id = '$t6')"

# --- 7. Correction versus a status change of an item of the same receipt -----
i7a="$(mk_item "$(new_uuid)" approved)"; i7b="$(mk_item "$(new_uuid)" approved)"; i7c="$(mk_item "$(new_uuid)" approved)"
t7="$(mk_tx "$(new_uuid)" 5000 refunded)"; mk_link "$i7a" "$t7" 3000; mk_link "$i7b" "$t7" 1000; mk_link "$i7c" "$t7" 1000
# The status change targets the item whose pair the correction removes: it
# waits, then sees a changed transaction set and fails with a 55000.
race correction-vs-status "$admin" \
  "$(correct_expr "$t7" "jsonb_build_array($(alloc "$i7b" 1000), $(alloc "$i7c" 1000))" "$(exp_now "$i7a" "$i7b" "$i7c")")" \
  "$acct_x" "$(st_call "$i7a" unexecuted "'未執行'" NULL)" subsidy_status_conflict
retry correction-vs-status "$acct_x" "$(st_call "$i7a" unexecuted "'未執行'" NULL)" ok
# The status change targets an item whose pair is unchanged: it waits on the
# receipt and item locks and then succeeds without a false conflict.
race correction-vs-status-unchanged "$admin" \
  "$(correct_expr "$t7" "jsonb_build_array($(alloc "$i7c" 1000))" "$(exp_now "$i7b" "$i7c")")" \
  "$acct_x" "$(st_call "$i7c" unexecuted "'未執行'" NULL)" ok
assert_sql "case 7: a and c unexecuted, only c still linked, b approved and unlinked" \
  "SELECT (SELECT count(*) = 2 FROM public.subsidy_items WHERE id IN ('$i7a', '$i7c') AND status = 'unexecuted')
      AND (SELECT status = 'approved' FROM public.subsidy_items WHERE id = '$i7b')
      AND (SELECT count(*) = 1 AND min(subsidy_item_id::text) = '$i7c'
           FROM public.subsidy_item_links WHERE transaction_id = '$t7')"

# --- 8a. V -> U first, approval of a pending purchase loses then succeeds ----
approve_expr() { # tx expectation
  echo "public.decide_linked_purchase('$1', $(tx_v "$1"), 'approve', NULL, '[]'::jsonb, '$2'::jsonb, NULL)"
}
i8a="$(mk_item "$(new_uuid)" approved)"; t8a="$(mk_tx "$(new_uuid)" 6000 approved)"; p8a="$(mk_tx "$(new_uuid)" 2000 pending)"
mk_link "$i8a" "$t8a" 6000; mk_link "$i8a" "$p8a" 2000
race unexecuted-vs-approve "$acct_x" "$(st_call "$i8a" unexecuted "'未執行'" NULL)" \
  "$acct_y" "$(approve_expr "$p8a" "$(exp_now "$i8a")")" subsidy_status_conflict
retry unexecuted-vs-approve "$acct_y" "$(approve_expr "$p8a" "$(exp_now "$i8a")")" ok

# --- 8b. Approval first, V -> U loses then succeeds ----------------------------
i8b="$(mk_item "$(new_uuid)" approved)"; t8b="$(mk_tx "$(new_uuid)" 6000 approved)"; p8b="$(mk_tx "$(new_uuid)" 2000 pending)"
mk_link "$i8b" "$t8b" 6000; mk_link "$i8b" "$p8b" 2000
race approve-vs-unexecuted "$acct_y" "$(approve_expr "$p8b" "$(exp_now "$i8b")")" \
  "$acct_x" "$(st_call "$i8b" unexecuted "'未執行'" NULL)" subsidy_status_conflict
retry approve-vs-unexecuted "$acct_x" "$(st_call "$i8b" unexecuted "'未執行'" NULL)" ok
assert_sql "case 8: both items unexecuted with approved purchases" \
  "SELECT (SELECT count(*) = 2 FROM public.subsidy_items WHERE id IN ('$i8a', '$i8b') AND status = 'unexecuted')
      AND (SELECT count(*) = 2 FROM public.transactions WHERE id IN ('$p8a', '$p8b') AND approval_status = 'approved')"

# --- 9a. Filing first, a 会計 group change through the Data API waits and is
# refused early: once the filing commits, the freeze guard (which sorts before
# the PR6c guard) reports the filing lock. No transaction lock is taken.
group_h="$(new_uuid)"
pg_value "INSERT INTO public.accounting_groups (id, name, type) VALUES ('$group_h', 'PR6c concurrency $group_h', 'general')" >/dev/null
i9a="$(mk_item "$(new_uuid)" receipt_received)"; t9a="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i9a" "$t9a" 10000
t9a_v="$(tx_v "$t9a")"
group_change() { echo "UPDATE public.subsidy_items SET accounting_group_id = '$group_h' WHERE id = '$1'"; }
race filing-vs-group-change "$acct_x" "$(st_call "$i9a" receipt_submitted "'提出'" NULL)" \
  "$acct_y" "$(group_change "$i9a")" subsidy_item_filing_locked
retry filing-vs-group-change "$acct_y" "$(group_change "$i9a")" subsidy_item_filing_locked
assert_sql "case 9a: filed in its group, one filing, the transaction unchanged" \
  "SELECT (SELECT filing_locked AND accounting_group_id = '$group_id' FROM public.subsidy_items WHERE id = '$i9a')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i9a')
      AND (SELECT version = $t9a_v AND accounting_group_id = '$group_id' FROM public.transactions WHERE id = '$t9a')"

# --- 9a'. Receipt check (V -> C, transactions then item) first, the group
# change waits on the item and is refused by the PR6c guard.
i9e="$(mk_item "$(new_uuid)" approved)"; t9e="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i9e" "$t9e" 10000
t9e_v="$(tx_v "$t9e")"
race confirm-vs-group-change "$acct_x" "$(st_call "$i9e" receipt_received NULL NULL)" \
  "$acct_y" "$(group_change "$i9e")" subsidy_item_linked_content_locked
retry confirm-vs-group-change "$acct_y" "$(group_change "$i9e")" subsidy_item_linked_content_locked
assert_sql "case 9a': receipt_received in its group, the transaction unchanged" \
  "SELECT (SELECT status = 'receipt_received' AND accounting_group_id = '$group_id' FROM public.subsidy_items WHERE id = '$i9e')
      AND (SELECT version = $t9e_v FROM public.transactions WHERE id = '$t9e')"

# --- 9b. Receipt check first, raising 申請額 through the Data API waits and is
# refused (S2: the acknowledgement given at entry into 領収書受領済 stays valid);
# the later C -> S filing records the unchanged amount.
i9b="$(mk_item "$(new_uuid)" approved)"; t9b="$(mk_tx "$(new_uuid)" 7000 approved)"; mk_link "$i9b" "$t9b" 7000
amount_change() { echo "UPDATE public.subsidy_items SET requested_amount = 20000 WHERE id = '$1'"; }
race confirm-vs-amount-change "$acct_x" "$(st_call "$i9b" receipt_received NULL true)" \
  "$acct_y" "$(amount_change "$i9b")" subsidy_item_linked_content_locked
retry confirm-vs-amount-change "$acct_x" "$(st_call "$i9b" receipt_submitted "'提出'" NULL)" ok
assert_sql "case 9b: the snapshot keeps the requested amount and the acknowledgement" \
  "SELECT (SELECT (snapshot -> 'totals' ->> 'requested_amount')::integer = 10000
              AND (snapshot -> 'totals' ->> 'partial_purchase_confirmed')::boolean
           FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i9b')
      AND (SELECT requested_amount = 10000 FROM public.subsidy_items WHERE id = '$i9b')"

# --- 9c. An allowed Data API edit first, filing waits, conflicts, then files --
i9c="$(mk_item "$(new_uuid)" receipt_received)"; t9c="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i9c" "$t9c" 10000
race remarks-vs-filing "$acct_y" "UPDATE public.subsidy_items SET remarks = '会計の備考' WHERE id = '$i9c'" \
  "$acct_x" "$(st_call "$i9c" receipt_submitted "'提出'" NULL)" subsidy_status_conflict
retry remarks-vs-filing "$acct_x" "$(st_call "$i9c" receipt_submitted "'提出'" NULL)" ok
# Without a race, a guarded change of a linked item with links in 審査通過
# is refused immediately.
i9d="$(mk_item "$(new_uuid)" approved)"; t9d="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i9d" "$t9d" 10000
retry group-change-unraced "$acct_y" "$(group_change "$i9d")" subsidy_item_linked_content_locked
assert_sql "case 9c/9d: remarks kept, filed once; the V item keeps its group" \
  "SELECT (SELECT filing_locked AND remarks = '会計の備考' FROM public.subsidy_items WHERE id = '$i9c')
      AND (SELECT count(*) = 1 FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i9c')
      AND (SELECT accounting_group_id = '$group_id' FROM public.subsidy_items WHERE id = '$i9d')"

# --- 10a. Filing first, receipt cleanup of the same path waits and refuses ---
i10a="$(mk_item "$(new_uuid)" receipt_received)"; t10a="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i10a" "$t10a" 10000
path10a="$applicant/pr6-$t10a.jpg"
claim_expr() { echo "public.claim_receipt_cleanup('$1', '$applicant')"; }
race filing-vs-claim "$acct_x" "$(st_call "$i10a" receipt_submitted "'提出'" NULL)" \
  service_role "$(claim_expr "$path10a")" ok
assert_sql "case 10a: the filed path was not claimed" \
  "SELECT NOT EXISTS (SELECT 1 FROM public.receipt_cleanup_claims WHERE path = '$path10a')
      AND (SELECT receipt_paths = ARRAY['$path10a'] FROM public.subsidy_item_filings WHERE subsidy_item_id = '$i10a')"

# --- 10b. Claim of an unreferenced path first, filing waits and succeeds -----
i10b="$(mk_item "$(new_uuid)" receipt_received)"; t10b="$(mk_tx "$(new_uuid)" 10000 approved)"; mk_link "$i10b" "$t10b" 10000
path10b="$applicant/pr6-unreferenced-$(new_uuid).jpg"
race claim-vs-filing service_role "$(claim_expr "$path10b")" \
  "$acct_x" "$(st_call "$i10b" receipt_submitted "'提出'" NULL)" ok
assert_sql "case 10b: claimed path is not referenced by any filing" \
  "SELECT EXISTS (SELECT 1 FROM public.receipt_cleanup_claims WHERE path = '$path10b')
      AND NOT EXISTS (SELECT 1 FROM public.subsidy_item_filings AS f, unnest(f.receipt_paths) AS p(path)
                      WHERE p.path = '$path10b')
      AND (SELECT filing_locked FROM public.subsidy_items WHERE id = '$i10b')"
if grep -q 'PR6_B_OK.*result false' "$log_dir/lifecycle-filing-vs-claim-b-$stamp.log"; then
  echo "[filing-vs-claim] claim returned false after waiting for the filing"
else
  cat "$log_dir/lifecycle-filing-vs-claim-b-$stamp.log" >&2
  echo "case 10a: the claim did not return false" >&2
  exit 1
fi

final_class40_check
echo "Subsidy lifecycle concurrency: PASS (20 two-session races with retries, including case 9)"
echo "Logs: $log_dir/lifecycle-*-$stamp.log"
