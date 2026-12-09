#!/usr/bin/env bash
# Two-session races for PR7 subsidy grant operations (7a; 7c guard races when installed).
# Spec: .claude/docs/plans/subsidy-pr7-spec.md section 10.2.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

command -v psql >/dev/null 2>&1 || { echo "psql is required" >&2; exit 1; }
status_json="$(supabase status --output json 2>/dev/null)"
database_url="$(python3 -c 'import json,sys; print(json.load(sys.stdin)["DB_URL"])' <<< "$status_json")"
[[ "$database_url" == "postgresql://postgres:postgres@127.0.0.1:54322/postgres" ]] || {
  echo "Refusing non-local database URL: $database_url" >&2; exit 1;
}

log_dir="$repo_root/.claude/logs/pr7"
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
  (:'accountant',:'accountant'||'@pr7-race.example.test'),
  (:'applicant',:'applicant'||'@pr7-race.example.test'),
  (:'admin',:'admin'||'@pr7-race.example.test');
INSERT INTO public.profiles(id,name,student_number,grade) VALUES
  (:'accountant','PR7 race accountant',:'accountant',2),
  (:'applicant','PR7 race applicant',:'applicant',2),
  (:'admin','PR7 race admin',:'admin',2);
INSERT INTO public.user_roles(user_id,role_id)
SELECT :'accountant',r.id FROM public.roles r WHERE r.name='会計' ORDER BY r.id LIMIT 1;
INSERT INTO public.user_roles(user_id,role_id)
SELECT :'admin',r.id FROM public.roles r WHERE r.type='admin' ORDER BY r.id LIMIT 1;
INSERT INTO public.accounting_groups(id,name,type) VALUES (:'group_id','PR7 race group '||:'group_id','general');
SQL

mk_item() { # returns id; item is already filed and grant eligible
  local id="$(new_uuid)"
  pg -q -v item="$id" -v applicant="$applicant" -v accountant="$accountant" -v group_id="$group_id" -v fy="$fy" <<'SQL'
INSERT INTO public.subsidy_items(id,category,term,expense_type,accounting_group_id,applicant_id,
  fiscal_year_id,name,requested_amount,approved_amount,justification,status,ledger_mode,filing_locked)
VALUES (:'item','activity',1,'equipment',:'group_id',:'applicant',:fy,
  'PR7 race '||:'item',10000,8000,'concurrency fixture','receipt_submitted','linked',true);
INSERT INTO public.subsidy_item_filings(subsidy_item_id,filing_no,item_version,from_status,filed_by,
  snapshot,snapshot_sha256,operation_id)
SELECT :'item',1,version,'receipt_received',:'accountant','{"schema_version":1}'::jsonb,repeat('a',64),gen_random_uuid()
FROM public.subsidy_items WHERE id=:'item';
SQL
  echo "$id"
}
mk_purchase_item() { # returns item_id purchase_transaction_id; file snapshot includes one approved purchase
  local item="$(new_uuid)" purchase="$(new_uuid)"
  pg -q -v item="$item" -v purchase="$purchase" -v applicant="$applicant" -v accountant="$accountant" \
    -v group_id="$group_id" -v fy="$fy" -v date_in_fy="$date_in_fy" -v wallet="$wallet" <<'SQL' || return 1
INSERT INTO public.subsidy_items(id,category,term,expense_type,accounting_group_id,applicant_id,
  fiscal_year_id,name,requested_amount,approved_amount,justification,status,ledger_mode)
VALUES (:'item','activity',1,'equipment',:'group_id',:'applicant',:fy,
  'PR7 purchase race '||:'item',10000,8000,'concurrency fixture','receipt_received','linked');
INSERT INTO public.transactions(id,date,amount,description,accounting_group_id,fiscal_year_id,
  financial_account_id,transaction_kind,approval_status,created_by,approved_by,approved_at,receipt_url)
VALUES (:'purchase',:'date_in_fy',-10000,'PR7 purchase race',:'group_id',:fy,:'wallet','expense','approved',
  :'applicant',:'accountant',now(),:'applicant'||'/pr7-purchase-'||:'purchase'||'.jpg');
INSERT INTO public.subsidy_item_links(subsidy_item_id,transaction_id,role,allocated_amount,created_by)
VALUES (:'item',:'purchase','purchase',10000,:'accountant');
SQL
  echo "$item $purchase"
}
exp_items() { pg_value "SELECT jsonb_agg(jsonb_build_object('id',id,'status',status,'version',version) ORDER BY id)::text FROM public.subsidy_items WHERE id IN ($*)"; }
item_version() { pg_value "SELECT version FROM public.subsidy_items WHERE id='$1'"; }
item_status() { pg_value "SELECT status FROM public.subsidy_items WHERE id='$1'"; }
tx_version() { pg_value "SELECT version FROM public.transactions WHERE id='$1'"; }
tx_status() { pg_value "SELECT approval_status FROM public.transactions WHERE id='$1'"; }
make_create() { # transaction, item, amount, allocation, expected JSON, receipt path or NULL
  local receipt="$6"
  echo "SELECT public.create_subsidy_grant('$1',jsonb_build_object('date','$date_in_fy'::date,'amount',$3,'accounting_group_id','$group_id','financial_account_id','$wallet','description','支援課入金','receipt_url',$receipt),jsonb_build_array(jsonb_build_object('subsidy_item_id','$2','allocated_amount',$4)),'$5'::jsonb)"
}
make_confirm() { # tx, tx-version, item, expected, complete bool
  local acknowledge="${6:-true}"
  echo "SELECT public.confirm_subsidy_grant('$1',$2,'[{\"subsidy_item_id\":\"$3\",\"complete\":$5}]'::jsonb,'$4'::jsonb,'並行確認',$acknowledge,false)"
}
make_cancel() { echo "SELECT public.cancel_subsidy_grant('$1',$2,'$3'::jsonb,'重複入金',false)"; }
make_void() { echo "SELECT public.void_subsidy_grant('$1',$2,'$3'::jsonb,'記録誤り',true,false)"; }
make_complete() { echo "SELECT public.complete_subsidy_grant_items('$1'::jsonb,'記録済み入金で完了',false)"; }
make_status() { echo "SELECT public.set_subsidy_status('$1','$2',$3,'$4','修正確認',NULL,false,false)"; }

session_preamble() {
  echo "BEGIN; SET LOCAL lock_timeout='15s'; SET LOCAL statement_timeout='30s';"
  if [[ "$1" == postgres ]]; then
    return
  elif [[ "$1" == service_role ]]; then
    echo "SET LOCAL ROLE service_role;"
  else
    echo "SET LOCAL ROLE authenticated;"
    echo "SELECT set_config('request.jwt.claims',jsonb_build_object('sub','$1','role','authenticated')::text,true);"
  fi
}

# A remains uncommitted at the barrier. B must wait and then match EXPECT:
# applied | replayed | false | exact SQLERRM with its SQLSTATE.
race() { # name actorA callA actorB callB expect expected_sqlstate
  local name="$1" actor_a="$2" call_a="$3" actor_b="$4" call_b="$5" expect="$6" expect_state="${7:-none}"
  local log_a="$log_dir/grant-${name}-a-${stamp}.log" log_b="$log_dir/grant-${name}-b-${stamp}.log"
  {
    session_preamble "$actor_a"; echo "$call_a;"
    echo '\echo PR7_A_HOLDING_UNCOMMITTED'; echo 'SELECT pg_catalog.pg_sleep(1.2);'; echo 'COMMIT;'
  } | pg >"$log_a" 2>&1 &
  local pid_a=$!
  for _ in $(seq 1 150); do
    grep -q 'PR7_A_HOLDING_UNCOMMITTED' "$log_a" && break
    kill -0 "$pid_a" 2>/dev/null || { cat "$log_a" >&2; echo "[$name] A exited before barrier" >&2; exit 1; }
    sleep 0.1
  done
  grep -q 'PR7_A_HOLDING_UNCOMMITTED' "$log_a" || { cat "$log_a" >&2; echo "[$name] no barrier" >&2; exit 1; }
  {
    session_preamble "$actor_b"
    echo "SELECT set_config('pr7.call', \$pr7call\$$call_b\$pr7call\$, true);"
    echo "SELECT set_config('pr7.expect', \$pr7expect\$$expect\$pr7expect\$, true);"
    echo "SELECT set_config('pr7.expect_state', \$pr7state\$$expect_state\$pr7state\$, true);"
    cat <<'SQL'
DO $$
DECLARE started timestamptz:=clock_timestamp(); result jsonb; waited interval;
BEGIN
  BEGIN
    IF current_setting('pr7.expect')='false' THEN
      EXECUTE 'SELECT to_jsonb(('||current_setting('pr7.call')||'))' INTO result;
    ELSE
      EXECUTE current_setting('pr7.call') INTO result;
    END IF;
    waited:=clock_timestamp()-started;
    IF current_setting('pr7.expect')='applied' AND result->>'applied'='true' THEN
      RAISE NOTICE 'PR7_B_APPLIED waited %',waited;
    ELSIF current_setting('pr7.expect')='replayed' AND result->>'replayed'='true' THEN
      RAISE NOTICE 'PR7_B_REPLAYED waited %',waited;
    ELSIF current_setting('pr7.expect')='false' AND result='false'::jsonb THEN
      RAISE NOTICE 'PR7_B_FALSE waited %',waited;
    ELSE RAISE EXCEPTION 'PR7_B_UNEXPECTED_RESULT %',result;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE LIKE '40%' THEN RAISE EXCEPTION 'PR7_B_CLASS40 % %',SQLSTATE,SQLERRM; END IF;
    IF SQLERRM LIKE 'PR7_B_%' THEN RAISE; END IF;
    waited:=clock_timestamp()-started;
    IF SQLERRM<>current_setting('pr7.expect')
      OR (current_setting('pr7.expect_state')<>'none' AND SQLSTATE<>current_setting('pr7.expect_state')) THEN
      RAISE EXCEPTION 'PR7_B_UNEXPECTED_ERROR % % expected % %',
        SQLSTATE,SQLERRM,current_setting('pr7.expect_state'),current_setting('pr7.expect');
    END IF;
    RAISE NOTICE 'PR7_B_ERROR % waited %',SQLERRM,waited;
  END;
  IF waited<interval '0.4 seconds' THEN RAISE EXCEPTION 'PR7_B_DID_NOT_WAIT %',waited; END IF;
END; $$;
COMMIT;
SQL
  } | pg >"$log_b" 2>&1 || { cat "$log_b" >&2; echo "[$name] B failed" >&2; exit 1; }
  wait "$pid_a" || { cat "$log_a" >&2; echo "[$name] A failed" >&2; exit 1; }
  if grep -Eq '40P01|40001|deadlock detected|could not serialize' "$log_a" "$log_b"; then
    echo "[$name] exposed class-40 failure" >&2; exit 1
  fi
  echo "[$name] $(grep -oE 'PR7_B_(APPLIED|REPLAYED|FALSE|ERROR) [^\"]*' "$log_b" | head -1)"
}
call_as() { { session_preamble "$1"; echo "$2; COMMIT;"; } | pg -q >/dev/null; }
assert_sql() {
  local got; got="$(pg_value "$2")"
  [[ "$got" == t ]] || { echo "ASSERTION FAILED: $1 (got $got)" >&2; exit 1; }
}
expect_error() { # call expression, expected SQLERRM, expected SQLSTATE, actor
  local log="$log_dir/grant-retry-$stamp.log"
  { session_preamble "$4"; echo "SELECT set_config('pr7.call', \$pr7call\$$1\$pr7call\$,true);"
    echo "SELECT set_config('pr7.expect', \$pr7expect\$$2\$pr7expect\$,true);"
    echo "SELECT set_config('pr7.expect_state', \$pr7state\$$3\$pr7state\$,true);"
    cat <<'SQL'
DO $$ BEGIN
  BEGIN EXECUTE current_setting('pr7.call'); RAISE EXCEPTION 'PR7_RETRY_UNEXPECTED_SUCCESS';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM='PR7_RETRY_UNEXPECTED_SUCCESS' THEN RAISE; END IF;
    IF SQLSTATE LIKE '40%' OR SQLSTATE<>current_setting('pr7.expect_state')
      OR SQLERRM<>current_setting('pr7.expect') THEN RAISE; END IF;
  END;
END; $$; COMMIT;
SQL
  } | pg >"$log" 2>&1 || { cat "$log" >&2; echo "retry did not return $3 $2" >&2; exit 1; }
}

# 1. Same UUID and business payload: a single create event and an authorized replay.
i1="$(mk_item)"; t1="$(new_uuid)"; e1="$(exp_items "'$i1'")"; c1="$(make_create "$t1" "$i1" 3000 3000 "$e1" NULL)"
race same-uuid "$accountant" "$c1" "$accountant" "$c1" replayed none
assert_sql "same UUID created one transaction, link and semantic event" \
  "SELECT (SELECT count(*)=1 FROM public.transactions WHERE id='$t1') AND (SELECT count(*)=1 FROM public.subsidy_item_links WHERE transaction_id='$t1') AND (SELECT count(*)=1 FROM public.audit_logs WHERE source='db_rpc' AND record_id='$t1')"

# 2. Same UUID but different amount is a stable idempotency conflict.
i2="$(mk_item)"; t2="$(new_uuid)"; e2="$(exp_items "'$i2'")"
race same-uuid-different-payload "$accountant" "$(make_create "$t2" "$i2" 3000 3000 "$e2" NULL)" \
  "$accountant" "$(make_create "$t2" "$i2" 3001 3001 "$e2" NULL)" subsidy_grant_idempotency_conflict 55000
assert_sql "idempotency conflict kept one transaction" "SELECT count(*)=1 AND min(amount)=3000 FROM public.transactions WHERE id='$t2'"

# 3. An ordinary uncommitted transaction INSERT wins the shared UUID. The
#    losing grant create must translate only the transactions PK collision.
i_collision="$(mk_item)"; t_collision="$(new_uuid)"; e_collision="$(exp_items "'$i_collision'")"
ordinary_collision="INSERT INTO public.transactions(id,date,amount,description,accounting_group_id,fiscal_year_id,financial_account_id,transaction_kind,approval_status,created_by) VALUES ('$t_collision','$date_in_fy',100,'ordinary transaction UUID race','$group_id',$fy,'$wallet','income','pending','$accountant')"
race ordinary-transaction-collision postgres "$ordinary_collision" "$accountant" \
  "$(make_create "$t_collision" "$i_collision" 1000 1000 "$e_collision" NULL)" \
  subsidy_grant_idempotency_conflict 55000
assert_sql "ordinary UUID winner remains unmodified and grant create leaves no artifacts" \
  "SELECT (SELECT count(*)=1 AND min(description)='ordinary transaction UUID race' AND min(amount)=100 FROM public.transactions WHERE id='$t_collision') AND NOT EXISTS(SELECT 1 FROM public.subsidy_item_links WHERE transaction_id='$t_collision') AND NOT EXISTS(SELECT 1 FROM private.subsidy_grant_requests WHERE transaction_id='$t_collision') AND (SELECT grant_revision=0 FROM public.subsidy_items WHERE id='$i_collision') AND NOT EXISTS(SELECT 1 FROM public.audit_logs WHERE record_id='$t_collision' AND source='db_rpc')"

# 4. Two different creates sharing one item serialize on its expected version;
#    a fresh-version retry registers a separate installment.
i3="$(mk_item)"; t3a="$(new_uuid)"; t3b="$(new_uuid)"; e3="$(exp_items "'$i3'")"
race same-item-create "$accountant" "$(make_create "$t3a" "$i3" 1000 1000 "$e3" NULL)" \
  "$accountant" "$(make_create "$t3b" "$i3" 1000 1000 "$e3" NULL)" subsidy_grant_conflict 55000
call_as "$accountant" "$(make_create "$t3b" "$i3" 1000 1000 "$(exp_items "'$i3'")" NULL)"
assert_sql "fresh retry registered the second installment" "SELECT (SELECT count(*)=2 FROM public.subsidy_item_links WHERE subsidy_item_id='$i3') AND (SELECT grant_revision=2 FROM public.subsidy_items WHERE id='$i3')"

# 4. Confirm × confirm on one transaction: one approval and no duplicate audit.
i4="$(mk_item)"; t4="$(new_uuid)"; e4="$(exp_items "'$i4'")"
call_as "$accountant" "$(make_create "$t4" "$i4" 1000 1000 "$e4" NULL)"
e4="$(exp_items "'$i4'")"; c4="$(make_confirm "$t4" "$(tx_version "$t4")" "$i4" "$e4" false)"
race confirm-confirm "$accountant" "$c4" "$accountant" "$c4" subsidy_grant_conflict 55000
expect_error "$(make_confirm "$t4" "$(tx_version "$t4")" "$i4" "$(exp_items "'$i4'")" false)" subsidy_grant_state_invalid 22023 "$accountant"
assert_sql "one received approval and one confirmation audit" "SELECT (SELECT approval_status='received' AND version=2 FROM public.transactions WHERE id='$t4') AND (SELECT count(*)=1 FROM public.audit_logs WHERE record_id='$t4' AND new_data->'_rpc'->>'name'='confirm_subsidy_grant')"

# 5. Confirm × cancel: one wins; retry of the losing operation sees a closed state.
i5="$(mk_item)"; t5="$(new_uuid)"; call_as "$accountant" "$(make_create "$t5" "$i5" 1000 1000 "$(exp_items "'$i5'")" NULL)"
e5="$(exp_items "'$i5'")"; v5="$(tx_version "$t5")"
race confirm-cancel "$accountant" "$(make_confirm "$t5" "$v5" "$i5" "$e5" false)" \
  "$accountant" "$(make_cancel "$t5" "$v5" "$e5")" subsidy_grant_conflict 55000
if [[ "$(tx_status "$t5")" == received ]]; then
  expect_error "$(make_cancel "$t5" "$(tx_version "$t5")" "$(exp_items "'$i5'")")" subsidy_grant_state_invalid 22023 "$accountant"
else
  expect_error "$(make_confirm "$t5" "$(tx_version "$t5")" "$i5" "$(exp_items "'$i5'")" false)" subsidy_grant_state_invalid 22023 "$accountant"
fi

# 6. Final confirmation × new installment: stale create loses, then paid state blocks retry.
i6="$(mk_item)"; t6="$(new_uuid)"; t6b="$(new_uuid)"
call_as "$accountant" "$(make_create "$t6" "$i6" 1000 1000 "$(exp_items "'$i6'")" NULL)"
e6="$(exp_items "'$i6'")"
race confirm-final-create "$accountant" "$(make_confirm "$t6" "$(tx_version "$t6")" "$i6" "$e6" true)" \
  "$accountant" "$(make_create "$t6b" "$i6" 1000 1000 "$e6" NULL)" subsidy_grant_conflict 55000
expect_error "$(make_create "$t6b" "$i6" 1000 1000 "$(exp_items "'$i6'")" NULL)" subsidy_grant_item_not_submitted 42501 "$accountant"
assert_sql "final confirmation paid once without a second transaction" "SELECT status='paid' AND grant_revision=2 FROM public.subsidy_items WHERE id='$i6' AND NOT EXISTS(SELECT 1 FROM public.transactions WHERE id='$t6b')"

# 7. Complete-existing × new create: winner bumps the item; the retry sees paid.
i7="$(mk_item)"; t7="$(new_uuid)"; t7b="$(new_uuid)"
call_as "$accountant" "$(make_create "$t7" "$i7" 1000 1000 "$(exp_items "'$i7'")" NULL)"
call_as "$accountant" "$(make_confirm "$t7" "$(tx_version "$t7")" "$i7" "$(exp_items "'$i7'")" false)"
e7="$(exp_items "'$i7'")"; done7="$(make_complete "$e7")"
race complete-create "$accountant" "$done7" "$accountant" "$(make_create "$t7b" "$i7" 500 500 "$e7" NULL)" subsidy_grant_conflict 55000
expect_error "$(make_create "$t7b" "$i7" 500 500 "$(exp_items "'$i7'")" NULL)" subsidy_grant_item_not_submitted 42501 "$accountant"

# 8. Complete-existing × complete-existing: one completion; fresh retry sees paid state.
i8="$(mk_item)"; t8="$(new_uuid)"
call_as "$accountant" "$(make_create "$t8" "$i8" 1000 1000 "$(exp_items "'$i8'")" NULL)"
call_as "$accountant" "$(make_confirm "$t8" "$(tx_version "$t8")" "$i8" "$(exp_items "'$i8'")" false)"
e8="$(exp_items "'$i8'")"; done8="$(make_complete "$e8")"
race complete-complete "$accountant" "$done8" "$accountant" "$done8" subsidy_grant_conflict 55000
expect_error "$(make_complete "$(exp_items "'$i8'")")" subsidy_grant_item_not_submitted 42501 "$accountant"
assert_sql "complete-existing did not create another transaction" "SELECT status='paid' AND grant_revision=3 FROM public.subsidy_items WHERE id='$i8' AND (SELECT count(*)=1 FROM public.subsidy_item_links WHERE subsidy_item_id='$i8')"

# 9. Q1 A void × confirmation of another installment: shared item lock serializes;
#    after refresh the other installment can be confirmed against the new history.
i9="$(mk_item)"; t9a="$(new_uuid)"; t9b="$(new_uuid)"
call_as "$accountant" "$(make_create "$t9a" "$i9" 1000 1000 "$(exp_items "'$i9'")" NULL)"
call_as "$accountant" "$(make_confirm "$t9a" "$(tx_version "$t9a")" "$i9" "$(exp_items "'$i9'")" false)"
call_as "$accountant" "$(make_create "$t9b" "$i9" 1000 1000 "$(exp_items "'$i9'")" NULL)"
e9="$(exp_items "'$i9'")"; v9="$(tx_version "$t9b")"
race void-confirm-installment "$admin" "$(make_void "$t9a" "$(tx_version "$t9a")" "$e9")" \
  "$accountant" "$(make_confirm "$t9b" "$v9" "$i9" "$e9" false)" subsidy_grant_conflict 55000
if [[ "$(tx_status "$t9a")" == received ]]; then
  expect_error "$(make_confirm "$t9b" "$(tx_version "$t9b")" "$i9" "$(exp_items "'$i9'")" false)" subsidy_grant_conflict 55000 "$accountant"
else
  call_as "$accountant" "$(make_confirm "$t9b" "$(tx_version "$t9b")" "$i9" "$(exp_items "'$i9'")" false)"
fi
assert_sql "void preserved both links and one received installment remains" "SELECT count(*)=2 FROM public.subsidy_item_links WHERE subsidy_item_id='$i9'"

# 10. Confirm two installments on one item: first commit invalidates the second
#     caller's item version; its fresh retry rechecks aggregate state and succeeds.
i12="$(mk_item)"; t12a="$(new_uuid)"; t12b="$(new_uuid)"
call_as "$accountant" "$(make_create "$t12a" "$i12" 1000 1000 "$(exp_items "'$i12'")" NULL)"
call_as "$accountant" "$(make_create "$t12b" "$i12" 1000 1000 "$(exp_items "'$i12'")" NULL)"
e12="$(exp_items "'$i12'")"; v12b="$(tx_version "$t12b")"
race confirm-installments "$accountant" "$(make_confirm "$t12a" "$(tx_version "$t12a")" "$i12" "$e12" false)" \
  "$accountant" "$(make_confirm "$t12b" "$v12b" "$i12" "$e12" false)" subsidy_grant_conflict 55000
call_as "$accountant" "$(make_confirm "$t12b" "$(tx_version "$t12b")" "$i12" "$(exp_items "'$i12'")" false)"
assert_sql "both separate installments were received exactly once" "SELECT (SELECT count(*)=2 FROM public.transactions WHERE id IN ('$t12a','$t12b') AND approval_status='received') AND ((private.subsidy_grant_aggregates('$i12')->>'received_total')::bigint=2000 AND (private.subsidy_grant_aggregates('$i12')->>'pending_grant_total')::bigint=0)"

# 11. Confirmation × backward status move: confirmation wins, stale status
#     request conflicts, and a fresh backward move retains received income.
purchase_fixture13="$(mk_purchase_item)"
read -r i13 p13 <<< "$purchase_fixture13"
call_as "$accountant" "SELECT public.set_subsidy_status('$i13','receipt_received',$(item_version "$i13"),'receipt_submitted','提出',NULL,false,NULL)"
t13="$(new_uuid)"
call_as "$accountant" "$(make_create "$t13" "$i13" 1000 1000 "$(exp_items "'$i13'")" NULL)"
e13="$(exp_items "'$i13'")"; stale_status13="SELECT public.set_subsidy_status('$i13','receipt_submitted',$(item_version "$i13"),'receipt_received','確認中',NULL,false,false)"
race confirm-backward-status "$accountant" "$(make_confirm "$t13" "$(tx_version "$t13")" "$i13" "$e13" true false)" \
  "$accountant" "$stale_status13" subsidy_status_conflict 55000
call_as "$accountant" "SELECT public.set_subsidy_status('$i13','paid',$(item_version "$i13"),'receipt_submitted','修正確認',NULL,false,false)"
assert_sql "backward status keeps the received grant and marks correction in progress" "SELECT (SELECT approval_status='received' FROM public.transactions WHERE id='$t13') AND (SELECT status='receipt_submitted' AND grant_revision=2 FROM public.subsidy_items WHERE id='$i13') AND (private.subsidy_grant_aggregates('$i13')->>'correction_in_progress')::boolean"

# 12. Grant confirmation × purchase reimbursement: grant wins the shared item
#     version, and a fresh reimbursement retry remains allowed by PR6 policy.
purchase_fixture16="$(mk_purchase_item)"
read -r i16 p16 <<< "$purchase_fixture16"
echo "[confirm-purchase-refund] item=$i16 purchase=$p16"
call_as "$accountant" "SELECT public.set_subsidy_status('$i16','receipt_received',$(item_version "$i16"),'receipt_submitted','提出',NULL,false,NULL)"
t16="$(new_uuid)"
call_as "$accountant" "$(make_create "$t16" "$i16" 500 500 "$(exp_items "'$i16'")" NULL)"
e16="$(exp_items "'$i16'")"; refund16="SELECT public.decide_linked_purchase('$p16',$(tx_version "$p16"),'refund',NULL,'[]'::jsonb,'$e16'::jsonb,'実払戻し')"
race confirm-purchase-refund "$accountant" "$(make_confirm "$t16" "$(tx_version "$t16")" "$i16" "$e16" false false)" \
  "$accountant" "$refund16" subsidy_status_conflict 55000
call_as "$accountant" "SELECT public.decide_linked_purchase('$p16',$(tx_version "$p16"),'refund',NULL,'[]'::jsonb,'$(exp_items "'$i16'")'::jsonb,'実払戻し')"
assert_sql "purchase reimbursement remains independent and grant income is retained" "SELECT (SELECT approval_status='refunded' FROM public.transactions WHERE id='$p16') AND (SELECT approval_status='received' FROM public.transactions WHERE id='$t16') AND (private.subsidy_grant_aggregates('$i16')->>'received_total')::bigint=500"

# 13. Q1 A void × backward status/recompletion: void wins the shared item lock;
#     after refresh the status request is a no-op and there is no income left to complete.
i14="$(mk_item)"; t14="$(new_uuid)"
call_as "$accountant" "$(make_create "$t14" "$i14" 1000 1000 "$(exp_items "'$i14'")" NULL)"
call_as "$accountant" "$(make_confirm "$t14" "$(tx_version "$t14")" "$i14" "$(exp_items "'$i14'")" true)"
e14="$(exp_items "'$i14'")"; status14="SELECT public.set_subsidy_status('$i14','paid',$(item_version "$i14"),'receipt_submitted','記録訂正',NULL,false,false)"
race void-backward-status "$admin" "$(make_void "$t14" "$(tx_version "$t14")" "$e14")" \
  "$accountant" "$status14" subsidy_status_conflict 55000
call_as "$accountant" "SELECT public.set_subsidy_status('$i14','receipt_submitted',$(item_version "$i14"),'receipt_submitted','更新確認',NULL,false,false)"
expect_error "$(make_complete "$(exp_items "'$i14'")")" subsidy_grant_received_required 42501 "$accountant"
assert_sql "void keeps a rejected history link and removes received income" "SELECT (SELECT approval_status='rejected' FROM public.transactions WHERE id='$t14') AND ((private.subsidy_grant_aggregates('$i14')->>'received_total')::bigint=0 AND (private.subsidy_grant_aggregates('$i14')->>'historical_grant_link_count')::bigint=1)"

# 14. Soft-delete first × create: the create waits, then visibility validation
#     refuses the deleted item rather than leaving a linked transaction behind.
i15="$(new_uuid)"
pg -q -v item="$i15" -v applicant="$applicant" -v group_id="$group_id" -v fy="$fy" <<'SQL'
INSERT INTO public.subsidy_items(id,category,term,expense_type,accounting_group_id,applicant_id,
  fiscal_year_id,name,requested_amount,approved_amount,justification,status,ledger_mode)
VALUES (:'item','activity',1,'equipment',:'group_id',:'applicant',:fy,
  'PR7 deletable race '||:'item',10000,8000,'concurrency fixture','receipt_submitted','linked');
SQL
t15="$(new_uuid)"; e15="$(exp_items "'$i15'")"
race delete-create "$accountant" "SELECT public.soft_delete_subsidy_item('$i15')" \
  "$accountant" "$(make_create "$t15" "$i15" 1000 1000 "$e15" NULL)" subsidy_item_not_found P0002
assert_sql "delete-first left no grant transaction or link" "SELECT (SELECT deleted_at IS NOT NULL FROM public.subsidy_items WHERE id='$i15') AND NOT EXISTS(SELECT 1 FROM public.transactions WHERE id='$t15') AND NOT EXISTS(SELECT 1 FROM public.subsidy_item_links WHERE transaction_id='$t15')"

# 15. Receipt cleanup claim × create with evidence. Claim-first is observed by
#     the transaction insert trigger; create-first makes cleanup return false.
i10="$(mk_item)"; t10="$(new_uuid)"; path10="$accountant/pr7-$t10.jpg"; e10="$(exp_items "'$i10'")"
race receipt-create "$accountant" "$(make_create "$t10" "$i10" 1000 1000 "$e10" "'$path10'")" \
  service_role "SELECT public.claim_receipt_cleanup('$path10','$accountant')" false none
assert_sql "committed grant retains its receipt path" "SELECT receipt_url='$path10' AND NOT EXISTS(SELECT 1 FROM public.receipt_cleanup_claims WHERE path='$path10') FROM public.transactions WHERE id='$t10'"
i11="$(mk_item)"; t11="$(new_uuid)"; path11="$accountant/pr7-$t11.jpg"; e11="$(exp_items "'$i11'")"
race cleanup-create service_role "SELECT public.claim_receipt_cleanup('$path11','$accountant')" \
  "$accountant" "$(make_create "$t11" "$i11" 1000 1000 "$e11" "'$path11'")" "Receipt upload has been discarded; upload it again" 23514
assert_sql "claimed receipt path was not attached to a grant" "SELECT EXISTS(SELECT 1 FROM public.receipt_cleanup_claims WHERE path='$path11') AND NOT EXISTS(SELECT 1 FROM public.transactions WHERE id='$t11')"

race_count=17
# 16-17. Stage 7c guard races, enabled only when the 7c guard is installed so
#        the script still runs against a 7a-only database.
if [[ "$(pg_value "SELECT count(*) FROM pg_catalog.pg_trigger WHERE tgrelid='public.transactions'::regclass AND tgname='a_guard_subsidy_grant_direct_writes'")" == 1 ]]; then
  wallet2="$(pg_value "SELECT id FROM public.financial_accounts WHERE is_active AND id<>'$wallet' ORDER BY display_order,id LIMIT 1")"
  [[ -n "$wallet2" ]] || { echo "A second active wallet is required for the 7c race" >&2; exit 1; }
  # 16. Confirmation holds the grant row; a Data API wallet edit waits, then is
  #     refused with the 7c key. The confirmation and totals are unaffected.
  i17="$(mk_item)"; t17="$(new_uuid)"
  call_as "$accountant" "$(make_create "$t17" "$i17" 1000 1000 "$(exp_items "'$i17'")" NULL)"
  direct_wallet17="UPDATE public.transactions SET financial_account_id='$wallet2', description='直接編集' WHERE id='$t17' RETURNING jsonb_build_object('applied',true)"
  race confirm-direct-wallet "$accountant" "$(make_confirm "$t17" "$(tx_version "$t17")" "$i17" "$(exp_items "'$i17'")" false)" \
    "$accountant" "$direct_wallet17" subsidy_grant_rpc_required_for_write 42501
  assert_sql "confirmation won and the direct wallet edit left no trace" "SELECT (SELECT approval_status='received' AND financial_account_id='$wallet' AND description='支援課入金' AND version=2 FROM public.transactions WHERE id='$t17') AND (private.subsidy_grant_aggregates('$i17')->>'received_total')::bigint=1000"
  # 17. An allowed remarks-only Data API edit holds the grant row; confirmation
  #     waits, conflicts on the bumped version, and a fresh retry succeeds.
  i18="$(mk_item)"; t18="$(new_uuid)"
  call_as "$accountant" "$(make_create "$t18" "$i18" 1000 1000 "$(exp_items "'$i18'")" NULL)"
  e18="$(exp_items "'$i18'")"; v18="$(tx_version "$t18")"
  race direct-remarks-confirm "$accountant" "UPDATE public.transactions SET remarks='入金メモ' WHERE id='$t18'" \
    "$accountant" "$(make_confirm "$t18" "$v18" "$i18" "$e18" false)" subsidy_grant_conflict 55000
  call_as "$accountant" "$(make_confirm "$t18" "$(tx_version "$t18")" "$i18" "$(exp_items "'$i18'")" false)"
  assert_sql "remarks edit kept and fresh confirmation received once" "SELECT (SELECT approval_status='received' AND remarks='入金メモ' AND version=3 FROM public.transactions WHERE id='$t18') AND (SELECT count(*)=1 FROM public.audit_logs WHERE record_id='$t18' AND new_data->'_rpc'->>'name'='confirm_subsidy_grant')"
  race_count=19
else
  echo "[7c] grant direct-write guard not installed; 7c races skipped"
fi

if grep -El '40P01|40001|deadlock detected|could not serialize' "$log_dir"/grant-*-$stamp.log >/dev/null 2>&1; then
  echo "A class-40 failure was found in this run's logs" >&2; exit 1
fi
restore_flag
trap - EXIT
echo "Subsidy grant concurrency: PASS ($race_count two-session races with independent retries)"
echo "Logs: $log_dir/grant-*-$stamp.log"
