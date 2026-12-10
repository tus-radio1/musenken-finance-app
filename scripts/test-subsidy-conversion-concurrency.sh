#!/usr/bin/env bash
# Two-session races for PR8 convert_subsidy_to_linked (stage 8a).
# Spec: .claude/docs/plans/subsidy-pr8-spec.md section 11.2.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

command -v psql >/dev/null 2>&1 || { echo "psql is required" >&2; exit 1; }
status_json="$(supabase status --output json 2>/dev/null)"
database_url="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["DB_URL"])' <<< "$status_json")"
[[ "$database_url" == "postgresql://postgres:postgres@127.0.0.1:54322/postgres" ]] || {
  echo "Refusing non-local database URL: $database_url" >&2; exit 1;
}

log_dir="$repo_root/.claude/logs/pr8"
mkdir -p "$log_dir"
stamp="$(date -u +%Y%m%dT%H%M%SZ)"
pg() { psql "$database_url" -X -v ON_ERROR_STOP=1 "$@"; }
pg_value() { psql "$database_url" -X -At -v ON_ERROR_STOP=1 -c "$1"; }
new_uuid() { python3 -c 'import uuid; print(uuid.uuid4())'; }

fy="$(pg_value 'SELECT year FROM public.fiscal_years WHERE is_current IS TRUE ORDER BY year DESC LIMIT 1')"
date_in_fy="$(pg_value "SELECT to_char(GREATEST(start_date,LEAST(end_date,current_date)),'YYYY-MM-DD') FROM public.fiscal_years WHERE year=$fy")"
wallet="$(pg_value "SELECT id FROM public.financial_accounts WHERE type='cash' AND is_active ORDER BY display_order,id LIMIT 1")"
[[ -n "$fy" && -n "$wallet" ]] || { echo "Local fixture data is incomplete" >&2; exit 1; }
accountant="$(new_uuid)"; applicant="$(new_uuid)"; admin="$(new_uuid)"; group_id="$(new_uuid)"
restore_flag() {
  pg_value "UPDATE public.system_config SET value='false' WHERE key='subsidy_linked_ledger_enabled'" >/dev/null || true
}
trap restore_flag EXIT
pg_value "UPDATE public.system_config SET value='true' WHERE key='subsidy_linked_ledger_enabled'" >/dev/null
pg -q -v accountant="$accountant" -v applicant="$applicant" -v admin="$admin" -v group_id="$group_id" <<'SQL'
INSERT INTO auth.users(id,email) VALUES
  (:'accountant',:'accountant'||'@pr8-race.example.test'),
  (:'applicant',:'applicant'||'@pr8-race.example.test'),
  (:'admin',:'admin'||'@pr8-race.example.test');
INSERT INTO public.profiles(id,name,student_number,grade) VALUES
  (:'accountant','PR8 race accountant',:'accountant',2),
  (:'applicant','PR8 race applicant',:'applicant',2),
  (:'admin','PR8 race admin',:'admin',2);
INSERT INTO public.user_roles(user_id,role_id)
SELECT :'accountant',r.id FROM public.roles r WHERE r.name='会計' ORDER BY r.id LIMIT 1;
INSERT INTO public.user_roles(user_id,role_id)
SELECT :'admin',r.id FROM public.roles r WHERE r.type='admin' ORDER BY r.id LIMIT 1;
INSERT INTO public.accounting_groups(id,name,type) VALUES (:'group_id','PR8 race group '||:'group_id','general');
SQL

# --- Fixtures ---------------------------------------------------------------
mk_item() { # status approved_amount actual_amount [ledger_mode] -> id
  local id; id="$(new_uuid)"
  pg -q -v item="$id" -v applicant="$applicant" -v group_id="$group_id" -v fy="$fy" \
    -v status="$1" -v approved="$2" -v actual="$3" -v mode="${4:-legacy_virtual}" <<'SQL'
INSERT INTO public.subsidy_items(id,category,term,expense_type,accounting_group_id,applicant_id,
  fiscal_year_id,name,requested_amount,approved_amount,actual_amount,justification,status,ledger_mode)
VALUES (:'item','activity',1,'equipment',:'group_id',:'applicant',:fy,'PR8 race '||:'item',10000,
  NULLIF(:'approved','')::integer,:actual,'concurrency fixture',:'status',:'mode');
SQL
  echo "$id"
}
mk_tx() { # amount -> id; a pending expense with a receipt created by the applicant
  local id; id="$(new_uuid)"
  pg -q -v tx="$id" -v applicant="$applicant" -v group_id="$group_id" -v fy="$fy" \
    -v date_in_fy="$date_in_fy" -v wallet="$wallet" -v amount="$1" <<'SQL'
INSERT INTO public.transactions(id,date,amount,description,accounting_group_id,fiscal_year_id,
  financial_account_id,transaction_kind,approval_status,created_by,receipt_url)
VALUES (:'tx',:'date_in_fy',-:amount,'PR8 race purchase',:'group_id',:fy,:'wallet','expense','pending',
  :'applicant',:'applicant'||'/pr8-'||:'tx'||'.jpg');
SQL
  echo "$id"
}
exp_items() { pg_value "SELECT jsonb_agg(jsonb_build_object('id',id,'status',status,'version',version) ORDER BY id)::text FROM public.subsidy_items WHERE id IN ($*)"; }
item_version() { pg_value "SELECT version FROM public.subsidy_items WHERE id='$1'"; }
item_status() { pg_value "SELECT status FROM public.subsidy_items WHERE id='$1'"; }
tx_version() { pg_value "SELECT version FROM public.transactions WHERE id='$1'"; }
# The §4.1 report delta, recomputed from the current row (what a fresh preview shows).
item_delta() {
  pg_value "SELECT jsonb_build_object('fiscal_year_id',fiscal_year_id,'accounting_group_id',accounting_group_id,
    'expenses',CASE WHEN ledger_mode='legacy_virtual' AND status IN ('approved','receipt_received','receipt_submitted','paid','unexecuted')
      AND COALESCE(actual_amount,0)>0 THEN -actual_amount ELSE 0 END,'pending',0,
    'income',CASE WHEN ledger_mode='legacy_virtual' AND status IN ('approved','receipt_received','receipt_submitted','paid')
      AND COALESCE(approved_amount,0)>0 THEN -approved_amount ELSE 0 END)::text
  FROM public.subsidy_items WHERE id='$1'"
}
tx_entry() { echo "{\"transaction_id\":\"$1\",\"expected_version\":$(tx_version "$1"),\"allocated_amount\":$2}"; }
make_convert() { # item, entries (comma separated JSON objects or empty); binds the current state
  echo "SELECT public.convert_subsidy_to_linked('$1','$(item_status "$1")',$(item_version "$1"),'[${2:-}]'::jsonb,'$(item_delta "$1")'::jsonb,'並行移行',false)"
}
make_status() { echo "SELECT public.set_subsidy_status('$1','$2',$3,'$4','並行確認',NULL,false,NULL)"; }
make_link() { # tx, allocations JSON, expected JSON
  echo "SELECT public.link_existing_subsidy_purchase('$1',$(tx_version "$1"),'$2'::jsonb,'$3'::jsonb)"
}
alloc() { echo "{\"subsidy_item_id\":\"$1\",\"allocated_amount\":$2}"; }

session_preamble() {
  echo "BEGIN; SET LOCAL lock_timeout='15s'; SET LOCAL statement_timeout='30s';"
  if [[ "$1" == postgres ]]; then
    return
  fi
  echo "SET LOCAL ROLE authenticated;"
  echo "SELECT set_config('request.jwt.claims',jsonb_build_object('sub','$1','role','authenticated')::text,true);"
}

# A remains uncommitted at the barrier. B must wait and then match EXPECT:
# applied | exact SQLERRM with its SQLSTATE.
race() { # name actorA callA actorB callB expect expected_sqlstate
  local name="$1" actor_a="$2" call_a="$3" actor_b="$4" call_b="$5" expect="$6" expect_state="${7:-none}"
  local application="pr8-race-$group_id"
  local log_a="$log_dir/conv-${name}-a-${stamp}.log" log_b="$log_dir/conv-${name}-b-${stamp}.log"
  {
    session_preamble "$actor_a"; echo "$call_a;"
    echo '\echo PR8_A_HOLDING_UNCOMMITTED'
    for _ in $(seq 1 150); do
      if [[ "$(pg_value "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name='$application' AND cardinality(pg_blocking_pids(pid)) > 0)")" == t ]]; then
        echo 'COMMIT;'
        exit 0
      fi
      sleep 0.1
    done
    echo "[$name] B did not reach its lock wait" >&2
    echo 'ROLLBACK;'
    echo 'SELECT 1 / 0;'
  } | pg >"$log_a" 2>&1 &
  local pid_a=$!
  for _ in $(seq 1 150); do
    grep -q 'PR8_A_HOLDING_UNCOMMITTED' "$log_a" && break
    kill -0 "$pid_a" 2>/dev/null || { cat "$log_a" >&2; echo "[$name] A exited before barrier" >&2; exit 1; }
    sleep 0.1
  done
  grep -q 'PR8_A_HOLDING_UNCOMMITTED' "$log_a" || { cat "$log_a" >&2; echo "[$name] no barrier" >&2; exit 1; }
  {
    echo "SET application_name = '$application';"
    session_preamble "$actor_b"
    echo "SELECT set_config('pr8.call', \$pr8call\$$call_b\$pr8call\$, true);"
    echo "SELECT set_config('pr8.expect', \$pr8expect\$$expect\$pr8expect\$, true);"
    echo "SELECT set_config('pr8.expect_state', \$pr8state\$$expect_state\$pr8state\$, true);"
    cat <<'SQL'
DO $$
DECLARE started timestamptz:=clock_timestamp(); result jsonb; waited interval;
BEGIN
  BEGIN
    EXECUTE current_setting('pr8.call') INTO result;
    waited:=clock_timestamp()-started;
    IF current_setting('pr8.expect')='applied' AND result->>'applied'='true' THEN
      RAISE NOTICE 'PR8_B_APPLIED waited %',waited;
    ELSE RAISE EXCEPTION 'PR8_B_UNEXPECTED_RESULT %',result;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE LIKE '40%' THEN RAISE EXCEPTION 'PR8_B_CLASS40 % %',SQLSTATE,SQLERRM; END IF;
    IF SQLERRM LIKE 'PR8_B_%' THEN RAISE; END IF;
    waited:=clock_timestamp()-started;
    IF SQLERRM<>current_setting('pr8.expect')
      OR (current_setting('pr8.expect_state')<>'none' AND SQLSTATE<>current_setting('pr8.expect_state')) THEN
      RAISE EXCEPTION 'PR8_B_UNEXPECTED_ERROR % % expected % %',
        SQLSTATE,SQLERRM,current_setting('pr8.expect_state'),current_setting('pr8.expect');
    END IF;
    RAISE NOTICE 'PR8_B_ERROR % waited %',SQLERRM,waited;
  END;
END; $$;
COMMIT;
SQL
  } | pg >"$log_b" 2>&1 || { cat "$log_b" >&2; echo "[$name] B failed" >&2; exit 1; }
  wait "$pid_a" || { cat "$log_a" >&2; echo "[$name] A failed" >&2; exit 1; }
  if grep -Eq '40P01|40001|deadlock detected|could not serialize' "$log_a" "$log_b"; then
    echo "[$name] exposed class-40 failure" >&2; exit 1
  fi
  echo "[$name] $(grep -oE 'PR8_B_(APPLIED|ERROR) [^\"]*' "$log_b" | head -1)"
  race_count=$((race_count + 1))
}
call_as() { { session_preamble "$1"; echo "$2; COMMIT;"; } | pg -q >/dev/null; }
assert_sql() {
  local got; got="$(pg_value "$2")"
  [[ "$got" == t ]] || { echo "ASSERTION FAILED: $1 (got $got)" >&2; exit 1; }
}
expect_error() { # call expression, expected SQLERRM, expected SQLSTATE, actor
  local log="$log_dir/conv-retry-$stamp.log"
  { session_preamble "$4"; echo "SELECT set_config('pr8.call', \$pr8call\$$1\$pr8call\$,true);"
    echo "SELECT set_config('pr8.expect', \$pr8expect\$$2\$pr8expect\$,true);"
    echo "SELECT set_config('pr8.expect_state', \$pr8state\$$3\$pr8state\$,true);"
    cat <<'SQL'
DO $$ BEGIN
  BEGIN EXECUTE current_setting('pr8.call'); RAISE EXCEPTION 'PR8_RETRY_UNEXPECTED_SUCCESS';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='PR8_RETRY_UNEXPECTED_SUCCESS' THEN RAISE; END IF;
    IF SQLSTATE LIKE '40%' OR SQLSTATE<>current_setting('pr8.expect_state')
      OR SQLERRM<>current_setting('pr8.expect') THEN RAISE; END IF;
  END;
END; $$; COMMIT;
SQL
  } | pg >>"$log" 2>&1 || { cat "$log" >&2; echo "retry did not return $3 $2" >&2; exit 1; }
}
conversions_of() { pg_value "SELECT count(*) FROM public.subsidy_item_conversions WHERE subsidy_item_id='$1'"; }

race_count=0

# 1. convert x convert on one item: one applied, the other 55000.
i1="$(mk_item pending '' 0)"; c1="$(make_convert "$i1")"
race convert-convert "$accountant" "$c1" "$accountant" "$c1" subsidy_conversion_conflict 55000
assert_sql "one conversion row and one conversion audit row" \
  "SELECT (SELECT count(*)=1 FROM public.subsidy_item_conversions WHERE subsidy_item_id='$i1') AND (SELECT count(*)=1 FROM public.audit_logs WHERE record_id='$i1' AND source='db_rpc' AND new_data->'_rpc'->>'name'='convert_subsidy_to_linked') AND (SELECT ledger_mode='linked' AND version=2 FROM public.subsidy_items WHERE id='$i1')"

# 2. set_subsidy_status first: the conversion conflicts; a fresh retry applies.
i2="$(mk_item pending '' 0)"; c2="$(make_convert "$i2")"
race status-convert "$accountant" "$(make_status "$i2" pending "$(item_version "$i2")" accounting_received)" \
  "$accountant" "$c2" subsidy_conversion_conflict 55000
assert_sql "the legacy status change won and the item is still legacy" \
  "SELECT status='accounting_received' AND ledger_mode='legacy_virtual' AND $(conversions_of "$i2")=0 FROM public.subsidy_items WHERE id='$i2'"
call_as "$accountant" "$(make_convert "$i2")"
assert_sql "fresh conversion after the status change applied" "SELECT ledger_mode='linked' FROM public.subsidy_items WHERE id='$i2'"

# 3. Conversion first: the stale legacy status change conflicts and never
#    changes the linked item.
i3="$(mk_item pending '' 0)"; v3="$(item_version "$i3")"
race convert-status "$accountant" "$(make_convert "$i3")" \
  "$accountant" "$(make_status "$i3" pending "$v3" accounting_received)" subsidy_status_conflict 55000
assert_sql "linked item kept its status and the conversion version" \
  "SELECT status='pending' AND ledger_mode='linked' AND version=2 FROM public.subsidy_items WHERE id='$i3'"

# 4. Manager Data API edit of 実経費額 first: the conversion conflicts.
i4="$(mk_item approved 8000 0)"; c4="$(make_convert "$i4")"
race edit-convert "$accountant" "UPDATE public.subsidy_items SET actual_amount=500 WHERE id='$i4'" \
  "$accountant" "$c4" subsidy_conversion_conflict 55000
assert_sql "the edit won and the item is still legacy" \
  "SELECT actual_amount=500 AND ledger_mode='legacy_virtual' FROM public.subsidy_items WHERE id='$i4'"

# 5. Conversion first: the Data API edit of 実経費額/算定額 is refused by S4.
i5="$(mk_item approved 8000 0)"
race convert-edit "$accountant" "$(make_convert "$i5")" "$accountant" \
  "UPDATE public.subsidy_items SET actual_amount=500, approved_amount=7000 WHERE id='$i5' RETURNING jsonb_build_object('applied',true)" \
  "subsidy_items: linked item must be changed through its RPC" 42501
assert_sql "linked item amounts are unchanged" \
  "SELECT actual_amount=0 AND approved_amount=8000 AND ledger_mode='linked' FROM public.subsidy_items WHERE id='$i5'"

# 6. soft_delete_subsidy_item first: the conversion does not find the item.
i6="$(mk_item pending '' 0)"; c6="$(make_convert "$i6")"
race delete-convert "$accountant" "SELECT public.soft_delete_subsidy_item('$i6')" \
  "$accountant" "$c6" subsidy_item_not_found P0002
assert_sql "deleted item was not converted" \
  "SELECT deleted_at IS NOT NULL AND ledger_mode='legacy_virtual' AND $(conversions_of "$i6")=0 FROM public.subsidy_items WHERE id='$i6'"

# 7. Conversion with an attachment first: soft delete is locked.
i7="$(mk_item approved 8000 3000)"; t7="$(mk_tx 3000)"
race convert-delete-linked "$accountant" "$(make_convert "$i7" "$(tx_entry "$t7" 3000)")" "$accountant" \
  "SELECT jsonb_build_object('applied', public.soft_delete_subsidy_item('$i7') IS NOT NULL)" \
  subsidy_item_linked_delete_locked 42501
assert_sql "converted item with an active link is not deleted" \
  "SELECT deleted_at IS NULL AND ledger_mode='linked' FROM public.subsidy_items WHERE id='$i7'"

# 8. Conversion without an attachment first: soft delete succeeds and the
#    conversion record remains.
i8="$(mk_item pending '' 0)"
race convert-delete-unlinked "$accountant" "$(make_convert "$i8")" "$accountant" \
  "SELECT jsonb_build_object('applied', public.soft_delete_subsidy_item('$i8') IS NOT NULL)" applied
assert_sql "item deleted after conversion and its record remains" \
  "SELECT deleted_at IS NOT NULL AND ledger_mode='linked' AND $(conversions_of "$i8")=1 FROM public.subsidy_items WHERE id='$i8'"

# 9. Ordinary Data API edit of T first: the conversion conflicts on T; a
#    fresh retry applies.
i9="$(mk_item approved 8000 0)"; t9="$(mk_tx 2000)"; c9="$(make_convert "$i9" "$(tx_entry "$t9" 2000)")"
race tx-edit-convert "$applicant" "UPDATE public.transactions SET description='申請者の編集' WHERE id='$t9'" \
  "$accountant" "$c9" subsidy_conversion_conflict 55000
call_as "$accountant" "$(make_convert "$i9" "$(tx_entry "$t9" 2000)")"
assert_sql "fresh retry attached the edited 経費申請" \
  "SELECT (SELECT ledger_mode='linked' FROM public.subsidy_items WHERE id='$i9') AND (SELECT description='申請者の編集' FROM public.transactions WHERE id='$t9') AND (SELECT count(*)=1 FROM public.subsidy_item_links WHERE transaction_id='$t9')"

# 10-12. Conversion first: Data API edit and approval of T are refused by the
#        PR5c guard; a Data API delete is refused earlier by the PR4 link guard.
i10="$(mk_item approved 8000 0)"; t10="$(mk_tx 2000)"
race convert-tx-edit "$accountant" "$(make_convert "$i10" "$(tx_entry "$t10" 2000)")" "$applicant" \
  "UPDATE public.transactions SET description='申請者の編集' WHERE id='$t10' RETURNING jsonb_build_object('applied',true)" \
  subsidy_purchase_rpc_required 42501
i11="$(mk_item approved 8000 0)"; t11="$(mk_tx 2000)"
race convert-tx-approve "$accountant" "$(make_convert "$i11" "$(tx_entry "$t11" 2000)")" "$accountant" \
  "UPDATE public.transactions SET approval_status='approved', approved_by='$accountant', approved_at=now() WHERE id='$t11' RETURNING jsonb_build_object('applied',true)" \
  subsidy_purchase_rpc_required 42501
i12="$(mk_item approved 8000 0)"; t12="$(mk_tx 2000)"
race convert-tx-delete "$accountant" "$(make_convert "$i12" "$(tx_entry "$t12" 2000)")" "$applicant" \
  "DELETE FROM public.transactions WHERE id='$t12' RETURNING jsonb_build_object('applied',true)" \
  "transactions: linked subsidy transaction cannot be deleted" 42501
assert_sql "attached 経費申請 kept content, approval and existence" \
  "SELECT (SELECT description='PR8 race purchase' FROM public.transactions WHERE id='$t10') AND (SELECT approval_status='pending' FROM public.transactions WHERE id='$t11') AND (SELECT count(*)=1 AND min(approval_status::text)='pending' FROM public.transactions WHERE id='$t12' AND deleted_at IS NULL) AND (SELECT count(*)=3 FROM public.subsidy_item_links WHERE transaction_id IN ('$t10','$t11','$t12'))"

# 13. link_existing_subsidy_purchase on T for another item first: the
#     conversion conflicts; a fresh retry applies while capacity remains.
y13="$(mk_item approved 8000 0 linked)"; i13="$(mk_item approved 8000 0)"; t13="$(mk_tx 6000)"
c13="$(make_convert "$i13" "$(tx_entry "$t13" 3000)")"
race link-convert "$accountant" "$(make_link "$t13" "[$(alloc "$y13" 2000)]" "$(exp_items "'$y13'")")" \
  "$accountant" "$c13" subsidy_conversion_conflict 55000
call_as "$accountant" "$(make_convert "$i13" "$(tx_entry "$t13" 3000)")"
assert_sql "both allocations exist within the receipt" \
  "SELECT count(*)=2 AND sum(allocated_amount)=5000 FROM public.subsidy_item_links WHERE transaction_id='$t13'"

# 14. Conversion first: the stale link_existing call conflicts; a fresh retry
#     that keeps the converted allocation applies.
y14="$(mk_item approved 8000 0 linked)"; i14="$(mk_item approved 8000 0)"; t14="$(mk_tx 6000)"
l14="$(make_link "$t14" "[$(alloc "$y14" 2000)]" "$(exp_items "'$y14'")")"
race convert-link "$accountant" "$(make_convert "$i14" "$(tx_entry "$t14" 3000)")" \
  "$accountant" "$l14" subsidy_purchase_conflict 55000
call_as "$accountant" "$(make_link "$t14" "[$(alloc "$i14" 3000),$(alloc "$y14" 2000)]" "$(exp_items "'$i14','$y14'")")"
assert_sql "converted allocation kept and the second allocation added" \
  "SELECT count(*)=2 AND sum(allocated_amount)=5000 FROM public.subsidy_item_links WHERE transaction_id='$t14'"

# 15. Two conversions attaching the same T to different items: the second
#     conflicts; a fresh retry applies (T is not refunded).
i15a="$(mk_item approved 8000 0)"; i15b="$(mk_item approved 8000 0)"; t15="$(mk_tx 6000)"
c15b="$(make_convert "$i15b" "$(tx_entry "$t15" 3000)")"
race convert-convert-same-tx "$accountant" "$(make_convert "$i15a" "$(tx_entry "$t15" 3000)")" \
  "$accountant" "$c15b" subsidy_conversion_conflict 55000
call_as "$accountant" "$(make_convert "$i15b" "$(tx_entry "$t15" 3000)")"
assert_sql "both conversions share the receipt" \
  "SELECT count(*)=2 AND sum(allocated_amount)=6000 FROM public.subsidy_item_links WHERE transaction_id='$t15'"

# 16. Refund of an already-linked T first: the conversion conflicts, and a
#     fresh retry is refused (PR5 Q1 = A).
y16="$(mk_item approved 8000 0 linked)"; i16="$(mk_item approved 8000 0)"; t16="$(mk_tx 3000)"
call_as "$accountant" "$(make_link "$t16" "[$(alloc "$y16" 2000)]" "$(exp_items "'$y16'")")"
call_as "$accountant" "SELECT public.decide_linked_purchase('$t16',$(tx_version "$t16"),'approve',NULL,'[]'::jsonb,'$(exp_items "'$y16'")'::jsonb,NULL)"
c16="$(make_convert "$i16" "$(tx_entry "$t16" 1000)")"
race refund-convert "$accountant" \
  "SELECT public.decide_linked_purchase('$t16',$(tx_version "$t16"),'refund',NULL,'[]'::jsonb,'$(exp_items "'$y16'")'::jsonb,NULL)" \
  "$accountant" "$c16" subsidy_conversion_conflict 55000
expect_error "$(make_convert "$i16" "$(tx_entry "$t16" 1000)")" subsidy_transition_consult_required 42501 "$accountant"
assert_sql "refunded 経費申請 kept its single link and the item stayed legacy" \
  "SELECT (SELECT approval_status='refunded' FROM public.transactions WHERE id='$t16') AND (SELECT count(*)=1 FROM public.subsidy_item_links WHERE transaction_id='$t16') AND (SELECT ledger_mode='legacy_virtual' FROM public.subsidy_items WHERE id='$i16')"

# 17. get_budget_usage during an uncommitted conversion sees all-before; after
#     the commit it sees all-after, which differs by exactly the delta.
budget_of() {
  { session_preamble "$accountant"
    echo "SELECT 'PR8_BUDGET '||expenses||' '||pending||' '||income FROM public.get_budget_usage($fy) WHERE accounting_group_id='$group_id';"
    echo "COMMIT;"
  } | pg -At 2>&1 | grep -oE 'PR8_BUDGET .*' || echo "PR8_BUDGET none"
}
i17="$(mk_item approved 8000 4000)"; t17="$(mk_tx 4000)"
before17="$(budget_of)"
log17="$log_dir/conv-budget-a-$stamp.log"
sampled17="$log17.sampled"
{ session_preamble "$accountant"; echo "$(make_convert "$i17" "$(tx_entry "$t17" 4000)");"
  echo '\echo PR8_A_HOLDING_UNCOMMITTED'
  for _ in $(seq 1 150); do
    if [[ -f "$sampled17" ]]; then
      echo 'COMMIT;'
      exit 0
    fi
    sleep 0.1
  done
  echo 'ROLLBACK;'
  echo 'SELECT 1 / 0;'
} | pg >"$log17" 2>&1 &
pid17=$!
for _ in $(seq 1 150); do grep -q 'PR8_A_HOLDING_UNCOMMITTED' "$log17" && break; sleep 0.1; done
grep -q 'PR8_A_HOLDING_UNCOMMITTED' "$log17" || { cat "$log17" >&2; echo "[budget] no barrier" >&2; exit 1; }
during17="$(budget_of)"
touch "$sampled17"
wait "$pid17" || { cat "$log17" >&2; echo "[budget] conversion failed" >&2; exit 1; }
rm -f "$sampled17"
after17="$(budget_of)"
[[ "$during17" == "$before17" ]] || { echo "[budget] reader saw a partial state: $before17 / $during17" >&2; exit 1; }
read -r _ be bp bi <<< "$before17"; read -r _ ae ap ai <<< "$after17"
python3 - "$be" "$bp" "$bi" "$ae" "$ap" "$ai" <<'PY' || { echo "[budget] after-state is not before + delta: $before17 / $after17" >&2; exit 1; }
import sys
from decimal import Decimal
be, bp, bi, ae, ap, ai = (Decimal(v) for v in sys.argv[1:])
# Virtual expense 4000 and income 8000 leave; the attached pending 4000
# 経費申請 was already counted as pending and stays.
assert (ae - be, ap - bp, ai - bi) == (Decimal(-4000), Decimal(0), Decimal(-8000)), (be, bp, bi, ae, ap, ai)
PY
echo "[budget-reader] before=during ($before17), after ($after17)"
race_count=$((race_count + 1))

if grep -El '40P01|40001|deadlock detected|could not serialize' "$log_dir"/conv-*-$stamp.log >/dev/null 2>&1; then
  echo "A class-40 failure was found in this run's logs" >&2; exit 1
fi
restore_flag
trap - EXIT
echo "Subsidy conversion concurrency: PASS ($race_count two-session races with independent retries)"
echo "Logs: $log_dir/conv-*-$stamp.log"
