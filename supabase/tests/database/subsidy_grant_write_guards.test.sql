-- PR7 7c: direct Data API writes to subsidy grant transactions are closed.
-- Spec: .claude/docs/plans/subsidy-pr7-spec.md sections 9 and 10.1 (7c).
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------
CREATE FUNCTION pg_temp.act(p_user uuid)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',
    jsonb_build_object('sub',p_user,'role','authenticated')::text,true);
$$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$
  SELECT version FROM public.transactions WHERE id=p_id;
$$;
CREATE FUNCTION pg_temp.exp(VARIADIC p_ids uuid[])
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id',si.id,'status',si.status,'version',si.version)
    ORDER BY si.id),'[]'::jsonb)
  FROM public.subsidy_items si WHERE si.id=ANY(p_ids);
$$;
-- Full current row, read past RLS, used to build same-value full-row payloads.
CREATE FUNCTION pg_temp.snap(p_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT to_jsonb(t) FROM public.transactions t WHERE t.id=p_id;
$$;
-- Runs one statement as the current role. Returns 'ok:<rows>' or
-- '<SQLSTATE>:<message>'; a failed statement is rolled back by the block.
CREATE FUNCTION pg_temp.try(p_sql text)
RETURNS text LANGUAGE plpgsql AS $$
DECLARE
  v_rows bigint;
BEGIN
  EXECUTE p_sql;
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN 'ok:' || v_rows;
EXCEPTION WHEN OTHERS THEN
  RETURN SQLSTATE || ':' || SQLERRM;
END;
$$;
-- A same-value full-row update, as a client that echoes the whole row would
-- send it: every column repeats its stored value except remarks/updated_at.
CREATE FUNCTION pg_temp.full_row_update(p_id uuid, p_remarks text)
RETURNS text LANGUAGE sql AS $$
  SELECT format($f$UPDATE public.transactions t SET
      id=r.id, date=r.date, amount=r.amount, description=r.description,
      accounting_group_id=r.accounting_group_id, fiscal_year_id=r.fiscal_year_id,
      approval_status=r.approval_status, receipt_url=r.receipt_url, created_by=r.created_by,
      approved_by=r.approved_by, approved_at=r.approved_at, rejected_reason=r.rejected_reason,
      remarks=%L, subsidy_item_id=r.subsidy_item_id, created_at=r.created_at,
      deleted_at=r.deleted_at, updated_at=now(), financial_account_id=r.financial_account_id,
      transaction_kind=r.transaction_kind, transfer_id=r.transfer_id, version=r.version,
      subsidy_purchase_revision=r.subsidy_purchase_revision
    FROM jsonb_populate_record(NULL::public.transactions, %L::jsonb) r
    WHERE t.id=%L$f$, p_remarks, pg_temp.snap(p_id), p_id);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.txv(uuid), pg_temp.exp(uuid[]), pg_temp.snap(uuid),
  pg_temp.try(text), pg_temp.full_row_update(uuid,text), pg_temp.act(uuid)
  TO authenticated, anon, service_role;

-- Every forbidden column change. Each expression differs from any stored value.
CREATE TEMP TABLE forbidden_change(name text PRIMARY KEY, set_clause text NOT NULL);
INSERT INTO forbidden_change VALUES
  ('approval_status', $$approval_status = (CASE WHEN approval_status='pending' THEN 'received' ELSE 'pending' END)::public.approval_status$$),
  ('approved_by', $$approved_by = CASE WHEN approved_by IS DISTINCT FROM 'c9000000-0000-4000-8000-000000000003'::uuid THEN 'c9000000-0000-4000-8000-000000000003'::uuid ELSE 'c9000000-0000-4000-8000-000000000002'::uuid END$$),
  ('approved_at', $$approved_at = COALESCE(approved_at, now()) - interval '1 day'$$),
  ('rejected_reason', $$rejected_reason = COALESCE(rejected_reason,'') || ' edited'$$),
  ('amount', $$amount = amount + 1$$),
  ('transaction_kind', $$transaction_kind = 'expense'$$),
  ('date', $$date = date - 1$$),
  ('fiscal_year_id', $$fiscal_year_id = fiscal_year_id - 1$$),
  ('accounting_group_id', $$accounting_group_id = 'c9300000-0000-4000-8000-000000000002'$$),
  ('financial_account_id', $$financial_account_id = 'c9700000-0000-4000-8000-000000000002'$$),
  ('description', $$description = description || ' edited'$$),
  ('created_by', $$created_by = CASE WHEN created_by IS DISTINCT FROM 'c9000000-0000-4000-8000-000000000003'::uuid THEN 'c9000000-0000-4000-8000-000000000003'::uuid ELSE 'c9000000-0000-4000-8000-000000000002'::uuid END$$),
  ('receipt_url', $$receipt_url = 'c9000000-0000-4000-8000-000000000002/grant-evidence-edit.jpg'$$),
  ('deleted_at', $$deleted_at = CASE WHEN deleted_at IS NULL THEN now() ELSE NULL END$$),
  ('subsidy_item_id', $$subsidy_item_id = 'c9500000-0000-4000-8000-000000000005'$$),
  ('transfer_id', $$transfer_id = gen_random_uuid()$$),
  ('subsidy_purchase_revision', $$subsidy_purchase_revision = subsidy_purchase_revision + 1$$),
  ('created_at', $$created_at = created_at - interval '1 day'$$),
  ('id', $$id = gen_random_uuid()$$),
  ('remarks_with_wallet', $$remarks = 'combined', financial_account_id = 'c9700000-0000-4000-8000-000000000002'$$);
GRANT SELECT ON forbidden_change TO authenticated;

-- ---------------------------------------------------------------------------
-- Fixture
-- ---------------------------------------------------------------------------
-- U1 applicant, U2 会計, U3 admin, U4 ordinary member who created a grant row.
INSERT INTO auth.users(id,email) VALUES
 ('c9000000-0000-4000-8000-000000000001','pr7c-applicant@example.test'),
 ('c9000000-0000-4000-8000-000000000002','pr7c-accounting@example.test'),
 ('c9000000-0000-4000-8000-000000000003','pr7c-admin@example.test'),
 ('c9000000-0000-4000-8000-000000000004','pr7c-creator@example.test');
INSERT INTO public.profiles(id,name,student_number,grade) VALUES
 ('c9000000-0000-4000-8000-000000000001','PR7c applicant','9990001',2),
 ('c9000000-0000-4000-8000-000000000002','PR7c accounting','9990002',2),
 ('c9000000-0000-4000-8000-000000000003','PR7c admin','9990003',2),
 ('c9000000-0000-4000-8000-000000000004','PR7c creator','9990004',2);
INSERT INTO public.user_roles(user_id,role_id)
SELECT 'c9000000-0000-4000-8000-000000000002',r.id FROM public.roles r WHERE r.name='会計'
ON CONFLICT DO NOTHING;
INSERT INTO public.user_roles(user_id,role_id)
SELECT 'c9000000-0000-4000-8000-000000000003',r.id FROM public.roles r WHERE r.type='admin'
ON CONFLICT DO NOTHING;
INSERT INTO public.accounting_groups(id,name,type) VALUES
 ('c9300000-0000-4000-8000-000000000001','PR7c group','general'),
 ('c9300000-0000-4000-8000-000000000002','PR7c other group','general');
INSERT INTO public.financial_accounts(id,name,type,is_active,display_order) VALUES
 ('c9700000-0000-4000-8000-000000000001','PR7c cash','cash',true,-9001),
 ('c9700000-0000-4000-8000-000000000002','PR7c bank','bank',true,-9002);

-- I1/I2: filed linked items for RPC grants. I3: unfiled linked item for
-- fixture grant rows (creator-owned and soft-deleted history). I4: linked
-- item with a purchase. I5: legacy item.
INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode,filing_locked
)
SELECT ('c9500000-0000-4000-8000-00000000000'||n)::uuid,'activity',1,'equipment',
  'c9300000-0000-4000-8000-000000000001','c9000000-0000-4000-8000-000000000001',fy.year,
  'PR7c item '||n,10000,8000,'7c guard test',
  CASE WHEN n<=2 THEN 'receipt_submitted' ELSE 'approved' END::public.subsidy_status,
  CASE WHEN n=5 THEN 'legacy_virtual' ELSE 'linked' END,
  n<=2
FROM generate_series(1,5) n CROSS JOIN public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_filings(subsidy_item_id,filing_no,item_version,from_status,filed_by,
  snapshot,snapshot_sha256,operation_id)
SELECT si.id,1,si.version,'receipt_received','c9000000-0000-4000-8000-000000000002',
  '{"schema_version":1}'::jsonb,repeat(n::text,64),
  ('c9800000-0000-4000-8000-00000000000'||n)::uuid
FROM generate_series(1,2) n
JOIN public.subsidy_items si ON si.id=('c9500000-0000-4000-8000-00000000000'||n)::uuid;

-- Fixture transactions (written by the owner):
--   T4 grant pending, created by U4, link to I3
--   T5 grant soft-deleted history, link to I3
--   T6 unlinked income by U2, T7 unlinked income by U4
--   T8 linked purchase by U4 on I4, T9 legacy income on I5
INSERT INTO public.transactions(
  id,date,amount,description,accounting_group_id,fiscal_year_id,financial_account_id,
  transaction_kind,approval_status,created_by,deleted_at,subsidy_item_id
)
SELECT v.id::uuid,current_date,v.amount,v.description,'c9300000-0000-4000-8000-000000000001',fy.year,
  'c9700000-0000-4000-8000-000000000001',v.kind,'pending',v.created_by::uuid,
  CASE WHEN v.deleted THEN now() END,v.subsidy_item_id::uuid
FROM (VALUES
  ('c9600000-0000-4000-8000-000000000004',2000,'PR7c creator grant','income','c9000000-0000-4000-8000-000000000004',false,NULL),
  ('c9600000-0000-4000-8000-000000000005',1000,'PR7c deleted grant','income','c9000000-0000-4000-8000-000000000002',true,NULL),
  ('c9600000-0000-4000-8000-000000000006',700,'PR7c ordinary income','income','c9000000-0000-4000-8000-000000000002',false,NULL),
  ('c9600000-0000-4000-8000-000000000007',600,'PR7c own ordinary income','income','c9000000-0000-4000-8000-000000000004',false,NULL),
  ('c9600000-0000-4000-8000-000000000008',-1500,'PR7c purchase','expense','c9000000-0000-4000-8000-000000000004',false,NULL),
  ('c9600000-0000-4000-8000-000000000009',800,'PR7c legacy income','income','c9000000-0000-4000-8000-000000000002',false,'c9500000-0000-4000-8000-000000000005')
) v(id,amount,description,kind,created_by,deleted,subsidy_item_id)
CROSS JOIN public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_links(subsidy_item_id,transaction_id,role,allocated_amount,created_by) VALUES
 ('c9500000-0000-4000-8000-000000000003','c9600000-0000-4000-8000-000000000004','grant',2000,'c9000000-0000-4000-8000-000000000002'),
 ('c9500000-0000-4000-8000-000000000003','c9600000-0000-4000-8000-000000000005','grant',1000,'c9000000-0000-4000-8000-000000000002'),
 ('c9500000-0000-4000-8000-000000000004','c9600000-0000-4000-8000-000000000008','purchase',1500,'c9000000-0000-4000-8000-000000000002');
SELECT lives_ok($$SET CONSTRAINTS ALL IMMEDIATE$$, 'the fixture satisfies the PR4 link invariants');
SET CONSTRAINTS ALL DEFERRED;

UPDATE public.system_config SET value='true' WHERE key='subsidy_linked_ledger_enabled';

-- RPC grants: T1 pending (I1), T2 received (I2), T3 rejected (I1).
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is((public.create_subsidy_grant('c9600000-0000-4000-8000-000000000001',
  jsonb_build_object('date',current_date::text,'amount',3000,'accounting_group_id','c9300000-0000-4000-8000-000000000001',
    'financial_account_id','c9700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c9500000-0000-4000-8000-000000000001","allocated_amount":3000}]'::jsonb,
  pg_temp.exp('c9500000-0000-4000-8000-000000000001'))->>'approval_status'),'pending',
  'fixture: pending grant created through the RPC');
SELECT is((public.create_subsidy_grant('c9600000-0000-4000-8000-000000000002',
  jsonb_build_object('date',current_date::text,'amount',3000,'accounting_group_id','c9300000-0000-4000-8000-000000000001',
    'financial_account_id','c9700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c9500000-0000-4000-8000-000000000002","allocated_amount":3000}]'::jsonb,
  pg_temp.exp('c9500000-0000-4000-8000-000000000002'))->>'approval_status'),'pending',
  'fixture: second grant created through the RPC');
SELECT is((public.confirm_subsidy_grant('c9600000-0000-4000-8000-000000000002',
  pg_temp.txv('c9600000-0000-4000-8000-000000000002'),
  '[{"subsidy_item_id":"c9500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c9500000-0000-4000-8000-000000000002'),'購入額超過を確認',true,false)->>'approval_status'),'received',
  'fixture: grant confirmed through the RPC');
SELECT is((public.create_subsidy_grant('c9600000-0000-4000-8000-000000000003',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c9300000-0000-4000-8000-000000000001',
    'financial_account_id','c9700000-0000-4000-8000-000000000001','description','誤登録'),
  '[{"subsidy_item_id":"c9500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c9500000-0000-4000-8000-000000000001'))->>'approval_status'),'pending',
  'fixture: grant to cancel created through the RPC');
SELECT is((public.cancel_subsidy_grant('c9600000-0000-4000-8000-000000000003',
  pg_temp.txv('c9600000-0000-4000-8000-000000000003'),
  pg_temp.exp('c9500000-0000-4000-8000-000000000001'),'誤登録',false)->>'approval_status'),'rejected',
  'fixture: grant cancelled through the RPC');
RESET ROLE;

CREATE TEMP TABLE grant_state(state text PRIMARY KEY, id uuid NOT NULL);
INSERT INTO grant_state VALUES
  ('pending','c9600000-0000-4000-8000-000000000001'),
  ('received','c9600000-0000-4000-8000-000000000002'),
  ('rejected','c9600000-0000-4000-8000-000000000003');
GRANT SELECT ON grant_state TO authenticated;

-- ---------------------------------------------------------------------------
-- Catalog contract
-- ---------------------------------------------------------------------------
SELECT is((SELECT pg_get_triggerdef(t.oid) FROM pg_trigger t
  WHERE t.tgrelid='public.transactions'::regclass AND t.tgname='a_guard_subsidy_grant_direct_writes'),
  'CREATE TRIGGER a_guard_subsidy_grant_direct_writes BEFORE DELETE OR UPDATE ON public.transactions FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_grant_direct_writes()',
  'the grant guard is a BEFORE UPDATE OR DELETE row trigger');
SELECT is((SELECT t.tgname::text FROM pg_trigger t
  WHERE t.tgrelid='public.transactions'::regclass AND NOT t.tgisinternal AND (t.tgtype & 2)=2
  ORDER BY t.tgname COLLATE "C" LIMIT 1),
  'a_guard_subsidy_grant_direct_writes','the grant guard fires before every other BEFORE trigger');
SELECT is((SELECT array_agg(t.tgname::text ORDER BY t.tgname COLLATE "C")
  FROM pg_trigger t
  WHERE t.tgrelid='public.transactions'::regclass AND NOT t.tgisinternal AND (t.tgtype & 2)=2
    AND t.tgname IN ('a_guard_subsidy_grant_direct_writes','guard_received_subsidy_grant',
      'guard_transactions_subsidy_links','subsidy_purchase_direct_write_guard')),
  ARRAY['a_guard_subsidy_grant_direct_writes','guard_received_subsidy_grant',
    'guard_transactions_subsidy_links','subsidy_purchase_direct_write_guard'],
  'installed BEFORE triggers fire grant guard, 7a received guard, PR4 link guard, PR5c guard in that order');
SELECT is((SELECT t.tgenabled::text FROM pg_trigger t
  WHERE t.tgrelid='public.transactions'::regclass AND t.tgname='a_guard_subsidy_grant_direct_writes'),
  'O','the grant guard is enabled');

SELECT ok((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
    AND pg_get_userbyid(p.proowner)='postgres' AND p.provolatile='s'
  FROM pg_proc p WHERE p.oid='private.transaction_has_any_grant_link(uuid)'::regprocedure),
  'the link helper is a postgres-owned STABLE definer with an empty search path');
SELECT ok(has_function_privilege('authenticated','private.transaction_has_any_grant_link(uuid)','EXECUTE')
  AND has_function_privilege('anon','private.transaction_has_any_grant_link(uuid)','EXECUTE')
  AND NOT has_function_privilege('service_role','private.transaction_has_any_grant_link(uuid)','EXECUTE')
  AND NOT EXISTS (SELECT 1 FROM pg_proc p, aclexplode(p.proacl) a
    WHERE p.oid='private.transaction_has_any_grant_link(uuid)'::regprocedure AND a.grantee=0),
  'only the Data API roles can execute the link helper; PUBLIC cannot');
SELECT ok((SELECT NOT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
    AND pg_get_userbyid(p.proowner)='postgres'
  FROM pg_proc p WHERE p.oid='private.guard_subsidy_grant_direct_writes()'::regprocedure),
  'the grant guard is a postgres-owned SECURITY INVOKER function with an empty search path');
SELECT ok(NOT has_function_privilege('authenticated','private.guard_subsidy_grant_direct_writes()','EXECUTE')
  AND NOT has_function_privilege('anon','private.guard_subsidy_grant_direct_writes()','EXECUTE')
  AND NOT has_function_privilege('service_role','private.guard_subsidy_grant_direct_writes()','EXECUTE'),
  'no API role can call the grant guard function directly');

-- The helper sees every grant link, including rejected and deleted history.
SELECT ok(private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000001')
  AND private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000002')
  AND private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000003')
  AND private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000004')
  AND private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000005'),
  'pending, received, rejected, creator-owned and soft-deleted grants all count as grant rows');
SELECT ok(NOT private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000006')
  AND NOT private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000008')
  AND NOT private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000009')
  AND NOT private.transaction_has_any_grant_link(NULL),
  'unlinked, purchase-linked, legacy and NULL ids are not grant rows');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000001');
SELECT ok(private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000005'),
  'RLS does not hide a deleted grant link from the helper');
RESET ROLE;

-- Links: no API write privilege or policy (unchanged by 7c).
SELECT ok(NOT has_table_privilege('authenticated','public.subsidy_item_links','INSERT')
  AND NOT has_table_privilege('authenticated','public.subsidy_item_links','UPDATE')
  AND NOT has_table_privilege('authenticated','public.subsidy_item_links','DELETE')
  AND NOT has_table_privilege('anon','public.subsidy_item_links','INSERT')
  AND NOT has_table_privilege('anon','public.subsidy_item_links','UPDATE')
  AND NOT has_table_privilege('anon','public.subsidy_item_links','DELETE')
  AND NOT has_table_privilege('service_role','public.subsidy_item_links','INSERT')
  AND NOT has_table_privilege('service_role','public.subsidy_item_links','UPDATE')
  AND NOT has_table_privilege('service_role','public.subsidy_item_links','DELETE'),
  'no API role has write privileges on subsidy_item_links');
SELECT ok(NOT has_any_column_privilege('authenticated','public.subsidy_item_links','INSERT')
  AND NOT has_any_column_privilege('authenticated','public.subsidy_item_links','UPDATE')
  AND NOT has_any_column_privilege('anon','public.subsidy_item_links','INSERT')
  AND NOT has_any_column_privilege('anon','public.subsidy_item_links','UPDATE')
  AND NOT has_any_column_privilege('service_role','public.subsidy_item_links','INSERT')
  AND NOT has_any_column_privilege('service_role','public.subsidy_item_links','UPDATE'),
  'no API role has a column-level write privilege on subsidy_item_links');
SELECT is((SELECT count(*) FROM pg_attribute att, aclexplode(att.attacl) a
  WHERE att.attrelid='public.subsidy_item_links'::regclass AND att.attnum>0 AND NOT att.attisdropped
    AND (a.grantee=0 OR a.grantee IN (SELECT oid FROM pg_roles
      WHERE rolname IN ('anon','authenticated','service_role')))
    AND a.privilege_type IN ('INSERT','UPDATE')),0::bigint,
  'no column ACL on subsidy_item_links grants INSERT or UPDATE to PUBLIC or an API role');
SELECT is((SELECT count(*) FROM pg_policies WHERE schemaname='public' AND tablename='subsidy_item_links'
  AND cmd IN ('ALL','INSERT','UPDATE','DELETE') AND permissive='PERMISSIVE'),0::bigint,
  'subsidy_item_links has no permissive write or FOR ALL policy');

-- Earlier guards are preserved byte-for-byte (CR-normalized hashes).
SELECT is((SELECT md5(replace(p.prosrc,E'\r','')) FROM pg_proc p
  WHERE p.oid='private.guard_subsidy_purchase_direct_writes()'::regprocedure),
  'b8670c8010010a929e8af78c25f9443b','the PR5c purchase guard body is unchanged');
SELECT is((SELECT md5(replace(p.prosrc,E'\r','')) FROM pg_proc p
  WHERE p.oid='private.guard_subsidy_items_linked_content()'::regprocedure),
  -- #215 (20261216100000) frees the requested amount before 審査通過; the pin moved
  -- from d3cef4f40a7760936979570964594ba4.
  'd8e112c32d3a4801c76c58917a055b44','the linked-item guard body is the #215 version');
SELECT is((SELECT md5(replace(p.prosrc,E'\r','')) FROM pg_proc p
  WHERE p.oid='public.guard_transactions_subsidy_links()'::regprocedure),
  '24f00ebd95e4006380c1196e87063f74','the PR4 transaction link guard body is unchanged');
SELECT is((SELECT md5(replace(p.prosrc,E'\r','')) FROM pg_proc p
  WHERE p.oid='private.guard_received_subsidy_grant()'::regprocedure),
  'f376ad8dcaecc8e4eaa0adbc83903283','the 7a received-grant guard body is unchanged');
SELECT is((SELECT count(*) FROM pg_trigger t WHERE t.tgrelid='public.transactions'::regclass
  AND t.tgname IN ('subsidy_purchase_direct_write_guard','guard_transactions_subsidy_links',
    'guard_received_subsidy_grant','zz_transactions_version') AND t.tgenabled='O'),
  4::bigint,'the earlier transaction guards remain installed and enabled');

-- ---------------------------------------------------------------------------
-- Forbidden UPDATEs: pending/received/rejected grants × 会計/admin
-- ---------------------------------------------------------------------------
CREATE TEMP TABLE matrix_before AS
SELECT t.id, to_jsonb(t) AS row_json FROM public.transactions t
WHERE t.id::text LIKE 'c9600000-%';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try(format('UPDATE public.transactions SET %s WHERE id=%L', f.set_clause, g.id)),
  '42501:subsidy_grant_rpc_required_for_write',
  format('会計 cannot change %s of a %s grant', f.name, g.state))
FROM forbidden_change f CROSS JOIN grant_state g ORDER BY g.state, f.name;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try(format('UPDATE public.transactions SET %s WHERE id=%L', f.set_clause, g.id)),
  '42501:subsidy_grant_rpc_required_for_write',
  format('admin cannot change %s of a %s grant', f.name, g.state))
FROM forbidden_change f CROSS JOIN grant_state g ORDER BY g.state, f.name;
-- The creator of a pending grant row (transactions_update_own) is refused too.
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000004');
SELECT is(pg_temp.try(format('UPDATE public.transactions SET %s WHERE id=%L', f.set_clause,
    'c9600000-0000-4000-8000-000000000004')),
  '42501:subsidy_grant_rpc_required_for_write',
  format('the creator cannot change %s of their pending grant', f.name))
FROM forbidden_change f ORDER BY f.name;
-- Soft-deleted grant history (visible to admin only) is protected equally.
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try(format('UPDATE public.transactions SET %s WHERE id=%L', f.set_clause,
    'c9600000-0000-4000-8000-000000000005')),
  '42501:subsidy_grant_rpc_required_for_write',
  format('admin cannot change %s of a soft-deleted grant', f.name))
FROM forbidden_change f ORDER BY f.name;

-- The version trigger still refuses a caller-supplied version on grant rows.
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try(format('UPDATE public.transactions SET version=version+1 WHERE id=%L', g.id)),
  '42501:transaction_version_managed_by_database',
  format('a caller-supplied version on a %s grant is refused', g.state))
FROM grant_state g ORDER BY g.state;
RESET ROLE;
SELECT is((SELECT count(*) FROM matrix_before b
  LEFT JOIN public.transactions t ON t.id=b.id
  WHERE t.id IS NULL OR to_jsonb(t) IS DISTINCT FROM b.row_json),0::bigint,
  'refused writes left every row byte-identical');

-- ---------------------------------------------------------------------------
-- Stable error precedence over the PR4 and 7a grant errors
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try($$UPDATE public.transactions SET approval_status='rejected', approved_by=NULL,
    approved_at=NULL, rejected_reason='記録誤り' WHERE id='c9600000-0000-4000-8000-000000000002'$$),
  '42501:subsidy_grant_rpc_required_for_write',
  'admin direct invalidation of a received grant (7a direct path) is closed');
SELECT is(pg_temp.try($$UPDATE public.transactions SET amount=amount+1 WHERE id='c9600000-0000-4000-8000-000000000002'$$),
  '42501:subsidy_grant_rpc_required_for_write',
  'the 7c key precedes subsidy_grant_received_immutable');
SELECT is(pg_temp.try($$UPDATE public.transactions SET approval_status='received', approved_by=auth.uid(),
    approved_at=now() WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:subsidy_grant_rpc_required_for_write','the 7c key precedes PR4 T5');
SELECT is(pg_temp.try($$UPDATE public.transactions SET amount=amount+1 WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:subsidy_grant_rpc_required_for_write','the 7c key precedes PR4 T4');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:subsidy_grant_rpc_required_for_write','the 7c key precedes PR4 T3');
RESET ROLE;

-- The older guards stay in force behind the 7c guard (checked with it
-- disabled inside this rolled-back test transaction).
ALTER TABLE public.transactions DISABLE TRIGGER a_guard_subsidy_grant_direct_writes;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try($$UPDATE public.transactions SET approval_status='received', approved_by=auth.uid(),
    approved_at=now() WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:transactions: linked subsidy grant must be confirmed through its RPC',
  'PR4 T5 remains behind the 7c guard');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:transactions: linked subsidy transaction cannot be deleted','PR4 T3 remains behind the 7c guard');
SELECT is(pg_temp.try($$UPDATE public.transactions SET amount=amount+1 WHERE id='c9600000-0000-4000-8000-000000000002'$$),
  '42501:subsidy_grant_received_immutable','7a received immutability remains behind the 7c guard');
RESET ROLE;
ALTER TABLE public.transactions ENABLE TRIGGER a_guard_subsidy_grant_direct_writes;

-- ---------------------------------------------------------------------------
-- Physical DELETE is refused for every grant state and actor
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try(format('DELETE FROM public.transactions WHERE id=%L', g.id)),
  '42501:subsidy_grant_rpc_required_for_write',format('会計 cannot delete a %s grant', g.state))
FROM grant_state g ORDER BY g.state;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try(format('DELETE FROM public.transactions WHERE id=%L', g.id)),
  '42501:subsidy_grant_rpc_required_for_write',format('admin cannot delete a %s grant', g.state))
FROM grant_state g ORDER BY g.state;
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000005'$$),
  '42501:subsidy_grant_rpc_required_for_write','admin cannot delete soft-deleted grant history');
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000004');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000004'$$),
  '42501:subsidy_grant_rpc_required_for_write','the creator cannot delete their pending grant');
RESET ROLE;
SET LOCAL ROLE anon;
SELECT is(pg_temp.try($$UPDATE public.transactions SET remarks='anon' WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  'ok:0','anon reaches no grant row to update');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000001'$$),
  'ok:0','anon reaches no grant row to delete');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN (
  'c9600000-0000-4000-8000-000000000001','c9600000-0000-4000-8000-000000000002',
  'c9600000-0000-4000-8000-000000000003','c9600000-0000-4000-8000-000000000004',
  'c9600000-0000-4000-8000-000000000005')),5::bigint,'every grant row survived the delete attempts');

-- ---------------------------------------------------------------------------
-- Allowed: remarks-only updates and same-value full-row payloads
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try(format('UPDATE public.transactions SET remarks=%L, updated_at=now() WHERE id=%L',
    '会計メモ '||g.state, g.id)),'ok:1',format('会計 may edit remarks of a %s grant', g.state))
FROM grant_state g ORDER BY g.state;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try(pg_temp.full_row_update(g.id, '管理者メモ '||g.state)),'ok:1',
  format('admin full-row payload with unchanged values and new remarks passes for a %s grant', g.state))
FROM grant_state g ORDER BY g.state;
SELECT is(pg_temp.try(format('UPDATE public.transactions SET remarks=%L WHERE id=%L',
    '削除済みメモ','c9600000-0000-4000-8000-000000000005')),'ok:1',
  'admin may edit remarks of soft-deleted grant history');
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000004');
SELECT is(pg_temp.try(pg_temp.full_row_update('c9600000-0000-4000-8000-000000000004','作成者メモ')),'ok:1',
  'the creator may send a full-row payload that changes only remarks');
RESET ROLE;
SELECT is((SELECT string_agg(t.remarks, ',' ORDER BY g.state) FROM grant_state g
  JOIN public.transactions t ON t.id=g.id),
  '管理者メモ pending,管理者メモ received,管理者メモ rejected','remarks updates were applied');
SELECT ok((SELECT t.amount=3000 AND t.description='支援課入金' AND t.approval_status='received'
    AND t.financial_account_id='c9700000-0000-4000-8000-000000000001'
  FROM public.transactions t WHERE t.id='c9600000-0000-4000-8000-000000000002'),
  'the received grant kept every non-remarks value');

-- A pure no-op full-row payload passes and does not bump the version.
CREATE TEMP TABLE noop_before AS SELECT pg_temp.txv('c9600000-0000-4000-8000-000000000001') AS v;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try(pg_temp.full_row_update('c9600000-0000-4000-8000-000000000001','管理者メモ pending')),
  'ok:1','a same-value full-row payload passes');
RESET ROLE;
SELECT is(pg_temp.txv('c9600000-0000-4000-8000-000000000001'),(SELECT v FROM noop_before),
  'a same-value payload does not bump the transaction version');

-- service_role is a trusted caller outside the Data API user roles: the 7c
-- guard does not apply (PR4 T6 and 7a immutability still bind it).
SET LOCAL ROLE service_role;
SELECT is(pg_temp.try($$UPDATE public.transactions SET description='支援課入金（訂正）'
    WHERE id='c9600000-0000-4000-8000-000000000004'$$),'ok:1',
  'service_role keeps its trusted maintenance path on an unlocked pending grant');
SELECT is(pg_temp.try($$UPDATE public.transactions SET amount=amount+1 WHERE id='c9600000-0000-4000-8000-000000000002'$$),
  '42501:subsidy_grant_received_immutable','service_role is still bound by received-grant immutability');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Links cannot be written; a standalone income cannot be attached
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try($$INSERT INTO public.subsidy_item_links(subsidy_item_id,transaction_id,role,allocated_amount,created_by)
    VALUES ('c9500000-0000-4000-8000-000000000003','c9600000-0000-4000-8000-000000000006','grant',700,auth.uid())$$),
  '42501:permission denied for table subsidy_item_links','会計 cannot attach a standalone income as a grant');
SELECT is(pg_temp.try($$UPDATE public.subsidy_item_links SET allocated_amount=allocated_amount
    WHERE transaction_id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:permission denied for table subsidy_item_links','会計 cannot update grant links');
SELECT is(pg_temp.try($$DELETE FROM public.subsidy_item_links WHERE transaction_id='c9600000-0000-4000-8000-000000000003'$$),
  '42501:permission denied for table subsidy_item_links','会計 cannot delete rejected grant links');
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try($$DELETE FROM public.subsidy_item_links WHERE transaction_id='c9600000-0000-4000-8000-000000000001'$$),
  '42501:permission denied for table subsidy_item_links','admin cannot delete grant links');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.subsidy_item_links WHERE role='grant'
  AND transaction_id::text LIKE 'c9600000-%'),5::bigint,'grant links are unchanged');
SELECT ok(NOT private.transaction_has_any_grant_link('c9600000-0000-4000-8000-000000000006'),
  'the standalone income stays ordinary');

-- ---------------------------------------------------------------------------
-- Unlinked income, purchases and legacy rows keep their behaviour
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is(pg_temp.try($$UPDATE public.transactions SET description='通常収入（訂正）',
    financial_account_id='c9700000-0000-4000-8000-000000000002', amount=750
    WHERE id='c9600000-0000-4000-8000-000000000006'$$),'ok:1',
  '会計 may still edit an unlinked income directly');
SELECT is(pg_temp.try($$UPDATE public.transactions SET description='旧方式収入（訂正）'
    WHERE id='c9600000-0000-4000-8000-000000000009'$$),'ok:1',
  '会計 may still edit a legacy subsidy income directly');
SELECT is(pg_temp.try($$UPDATE public.transactions SET remarks='purchase note'
    WHERE id='c9600000-0000-4000-8000-000000000008'$$),
  '42501:subsidy_purchase_rpc_required','purchase rows still report the PR5c key');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000008'$$),
  '42501:transactions: linked subsidy transaction cannot be deleted','purchase rows still report PR4 T3 on delete');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000006'$$),'ok:1',
  '会計 may still delete an unlinked income');
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000004');
SELECT is(pg_temp.try($$UPDATE public.transactions SET description='自分の収入（訂正）', amount=650
    WHERE id='c9600000-0000-4000-8000-000000000007'$$),'ok:1',
  'a creator may still edit their own pending unlinked income');
SELECT is(pg_temp.try($$DELETE FROM public.transactions WHERE id='c9600000-0000-4000-8000-000000000007'$$),'ok:1',
  'a creator may still delete their own pending unlinked income');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Grant revision protection (7a) is still in force
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT throws_ok($$UPDATE public.subsidy_items SET grant_revision=grant_revision+1
  WHERE id='c9500000-0000-4000-8000-000000000003'$$,'42501','subsidy_grant_rpc_required',
  'admin cannot write grant_revision directly');
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT throws_ok($$UPDATE public.subsidy_items SET grant_revision=grant_revision+1
  WHERE id='c9500000-0000-4000-8000-000000000003'$$,'42501','subsidy_grant_rpc_required',
  'service_role cannot write grant_revision directly');
RESET ROLE;

-- ---------------------------------------------------------------------------
-- Trusted grant RPCs still work with the guard installed
-- ---------------------------------------------------------------------------
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000002');
SELECT is((public.confirm_subsidy_grant('c9600000-0000-4000-8000-000000000001',
  pg_temp.txv('c9600000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c9500000-0000-4000-8000-000000000001","complete":false}]'::jsonb,
  pg_temp.exp('c9500000-0000-4000-8000-000000000001'),'購入額超過を確認',true,false)->>'approval_status'),'received',
  'confirm still works on a pending grant after a remarks edit');
SELECT is((public.complete_subsidy_grant_items(pg_temp.exp('c9500000-0000-4000-8000-000000000002'),
  '分割入金で受領完了',false)->>'applied'),'true','complete-existing still works');
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id='c9500000-0000-4000-8000-000000000002'),
  'paid','complete-existing marked the item paid');
SELECT is((public.create_subsidy_grant('c9600000-0000-4000-8000-000000000010',
  jsonb_build_object('date',current_date::text,'amount',500,'accounting_group_id','c9300000-0000-4000-8000-000000000001',
    'financial_account_id','c9700000-0000-4000-8000-000000000001','description','追加入金'),
  '[{"subsidy_item_id":"c9500000-0000-4000-8000-000000000001","allocated_amount":500}]'::jsonb,
  pg_temp.exp('c9500000-0000-4000-8000-000000000001'))->>'approval_status'),'pending',
  'create still works');
SELECT is((public.cancel_subsidy_grant('c9600000-0000-4000-8000-000000000010',
  pg_temp.txv('c9600000-0000-4000-8000-000000000010'),
  pg_temp.exp('c9500000-0000-4000-8000-000000000001'),'重複登録',false)->>'approval_status'),'rejected',
  'cancel still works');
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is((public.void_subsidy_grant('c9600000-0000-4000-8000-000000000002',
  pg_temp.txv('c9600000-0000-4000-8000-000000000002'),
  pg_temp.exp('c9500000-0000-4000-8000-000000000002'),'記録誤り',true,false)->>'approval_status'),'rejected',
  'admin void still works on a received grant');
RESET ROLE;
SELECT ok((SELECT t.approval_status='rejected' AND t.amount=3000 AND t.deleted_at IS NULL
  FROM public.transactions t WHERE t.id='c9600000-0000-4000-8000-000000000002')
  AND (SELECT status='receipt_submitted' FROM public.subsidy_items WHERE id='c9500000-0000-4000-8000-000000000002')
  AND (SELECT count(*)=1 FROM public.subsidy_item_links WHERE transaction_id='c9600000-0000-4000-8000-000000000002'),
  'void kept the transaction and link and reopened the paid item');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c9000000-0000-4000-8000-000000000003');
SELECT is(pg_temp.try($$UPDATE public.transactions SET financial_account_id='c9700000-0000-4000-8000-000000000002'
    WHERE id='c9600000-0000-4000-8000-000000000002'$$),
  '42501:subsidy_grant_rpc_required_for_write','a voided grant stays protected');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
