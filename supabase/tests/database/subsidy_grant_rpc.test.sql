-- PR7 7a grant RPC catalog, permissions, idempotency and lifecycle.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

CREATE FUNCTION pg_temp.act(p_user uuid)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims', jsonb_build_object('sub',p_user,'role','authenticated')::text,true);
$$;
CREATE FUNCTION pg_temp.itemv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$ SELECT version FROM public.subsidy_items WHERE id=p_id; $$;
CREATE FUNCTION pg_temp.txv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$ SELECT version FROM public.transactions WHERE id=p_id; $$;
CREATE FUNCTION pg_temp.agg(p_id uuid)
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$ SELECT private.subsidy_grant_aggregates(p_id); $$;
CREATE FUNCTION pg_temp.exp(VARIADIC p_ids uuid[])
RETURNS jsonb LANGUAGE sql SECURITY DEFINER AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id',si.id,'status',si.status,'version',si.version) ORDER BY si.id),'[]'::jsonb)
  FROM public.subsidy_items si WHERE si.id=ANY(p_ids);
$$;
GRANT EXECUTE ON FUNCTION pg_temp.itemv(uuid),pg_temp.txv(uuid),pg_temp.agg(uuid),pg_temp.exp(uuid[]) TO authenticated;

INSERT INTO auth.users(id,email) VALUES
 ('c7000000-0000-4000-8000-000000000001','pr7-grant-applicant@example.test'),
 ('c7000000-0000-4000-8000-000000000002','pr7-grant-accounting@example.test'),
 ('c7000000-0000-4000-8000-000000000003','pr7-grant-admin@example.test'),
 ('c7000000-0000-4000-8000-000000000004','pr7-grant-second-applicant@example.test'),
 ('c7000000-0000-4000-8000-000000000005','pr7-grant-tier7@example.test'),
 ('c7000000-0000-4000-8000-000000000006','pr7-grant-password-pending@example.test'),
 ('c7000000-0000-4000-8000-000000000007','pr7-grant-deleted-profile@example.test');
INSERT INTO public.profiles(id,name,student_number,grade) VALUES
 ('c7000000-0000-4000-8000-000000000001','PR7 grant applicant','9970001',2),
 ('c7000000-0000-4000-8000-000000000002','PR7 grant accounting','9970002',2),
 ('c7000000-0000-4000-8000-000000000003','PR7 grant admin','9970003',2),
 ('c7000000-0000-4000-8000-000000000004','PR7 grant second applicant','9970004',2),
 ('c7000000-0000-4000-8000-000000000005','PR7 grant tier 7','9970005',2),
 ('c7000000-0000-4000-8000-000000000006','PR7 grant password pending','9970006',2),
 ('c7000000-0000-4000-8000-000000000007','PR7 grant deleted profile','9970007',2);
INSERT INTO public.user_roles(user_id,role_id)
SELECT 'c7000000-0000-4000-8000-000000000002',r.id FROM public.roles r WHERE r.name='会計'
ON CONFLICT DO NOTHING;
INSERT INTO public.user_roles(user_id,role_id)
SELECT 'c7000000-0000-4000-8000-000000000003',r.id FROM public.roles r WHERE r.type='admin'
ON CONFLICT DO NOTHING;
INSERT INTO public.user_roles(user_id,role_id)
SELECT uid,r.id FROM (VALUES
  ('c7000000-0000-4000-8000-000000000005'::uuid),
  ('c7000000-0000-4000-8000-000000000006'::uuid),
  ('c7000000-0000-4000-8000-000000000007'::uuid)
) users(uid) CROSS JOIN public.roles r WHERE r.name='会計'
ON CONFLICT DO NOTHING;
INSERT INTO public.user_roles(user_id,role_id)
SELECT 'c7000000-0000-4000-8000-000000000005',r.id FROM public.roles r WHERE r.name='仮部員'
ON CONFLICT DO NOTHING;
UPDATE public.profiles SET deleted_at=now() WHERE id='c7000000-0000-4000-8000-000000000007';
INSERT INTO public.accounting_groups(id,name,type) VALUES
 ('c7300000-0000-4000-8000-000000000001','PR7 grant group','general'),
 ('c7300000-0000-4000-8000-000000000002','PR7 other grant group','general');
INSERT INTO public.fiscal_years(year,start_date,end_date,is_current)
VALUES (2025,DATE '2025-04-01',DATE '2026-03-31',false)
ON CONFLICT (year) DO NOTHING;
INSERT INTO public.financial_accounts(id,name,type,is_active,display_order) VALUES
 ('c7700000-0000-4000-8000-000000000001','PR7 grant cash','cash',true,-7000);

INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode,filing_locked
)
SELECT ('c7500000-0000-4000-8000-00000000000' || n)::uuid,'activity',1,'equipment',
  'c7300000-0000-4000-8000-000000000001',
  CASE WHEN n=2 THEN 'c7000000-0000-4000-8000-000000000004'::uuid
       ELSE 'c7000000-0000-4000-8000-000000000001'::uuid END,fy.year,
  'PR7 grant item '||n,10000,8000,'grant test','receipt_submitted','linked',true
FROM generate_series(1,2) n CROSS JOIN public.fiscal_years fy WHERE fy.is_current IS TRUE;
-- Third filed item is reserved for cancellation and negative-path cases.
INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode,filing_locked
)
SELECT 'c7500000-0000-4000-8000-000000000003','activity',1,'equipment',
  'c7300000-0000-4000-8000-000000000001','c7000000-0000-4000-8000-000000000001',fy.year,
  'PR7 grant cancellation item',10000,8000,'grant test','receipt_submitted','linked',true
FROM public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_filings(subsidy_item_id,filing_no,item_version,from_status,filed_by,
  snapshot,snapshot_sha256,operation_id)
SELECT id,1,version,'receipt_received','c7000000-0000-4000-8000-000000000002',
  '{"schema_version":1}'::jsonb,repeat('b',64),'c7800000-0000-4000-8000-000000000003'
FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000003';
INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode,filing_locked
)
SELECT 'c7500000-0000-4000-8000-000000000004','activity',1,'equipment',
  'c7300000-0000-4000-8000-000000000001','c7000000-0000-4000-8000-000000000001',fy.year,
  'PR7 grant overpayment item',10000,8000,'overpayment test','receipt_submitted','linked',true
FROM public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_filings(subsidy_item_id,filing_no,item_version,from_status,filed_by,
  snapshot,snapshot_sha256,operation_id)
SELECT id,1,version,'receipt_received','c7000000-0000-4000-8000-000000000002',
  '{"schema_version":1}'::jsonb,repeat('c',64),'c7800000-0000-4000-8000-000000000004'
FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000004';
INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode,filing_locked
)
SELECT 'c7500000-0000-4000-8000-000000000005','activity',1,'equipment',
  'c7300000-0000-4000-8000-000000000002','c7000000-0000-4000-8000-000000000004',fy.year,
  'PR7 cross-group item',10000,8000,'cross-group test','receipt_submitted','linked',true
FROM public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_filings(subsidy_item_id,filing_no,item_version,from_status,filed_by,
  snapshot,snapshot_sha256,operation_id)
SELECT id,1,version,'receipt_received','c7000000-0000-4000-8000-000000000002',
  '{"schema_version":1}'::jsonb,repeat('d',64),'c7800000-0000-4000-8000-000000000005'
FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000005';
INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode,filing_locked
)
SELECT 'c7500000-0000-4000-8000-000000000006','activity',1,'equipment',
  'c7300000-0000-4000-8000-000000000001','c7000000-0000-4000-8000-000000000001',fy.year,
  'PR7 mixed received-history item',10000,8000,'mixed history test','receipt_submitted','linked',true
FROM public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_filings(subsidy_item_id,filing_no,item_version,from_status,filed_by,
  snapshot,snapshot_sha256,operation_id)
SELECT id,1,version,'receipt_received','c7000000-0000-4000-8000-000000000002',
  '{"schema_version":1}'::jsonb,repeat('e',64),'c7800000-0000-4000-8000-000000000006'
FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000006';

INSERT INTO public.transactions(
  id,date,amount,description,accounting_group_id,fiscal_year_id,financial_account_id,
  transaction_kind,approval_status,created_by,approved_by,approved_at,receipt_url
)
SELECT ('c7600000-0000-4000-8000-00000000000' || n)::uuid,current_date,-10000,
  'PR7 grant purchase '||n,'c7300000-0000-4000-8000-000000000001',fy.year,
  'c7700000-0000-4000-8000-000000000001','expense','approved',
  'c7000000-0000-4000-8000-000000000001','c7000000-0000-4000-8000-000000000002',now(),
  'c7000000-0000-4000-8000-000000000001/pr7-purchase-'||n||'.jpg'
FROM generate_series(1,2) n CROSS JOIN public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_links(subsidy_item_id,transaction_id,role,allocated_amount,created_by)
SELECT ('c7500000-0000-4000-8000-00000000000' || n)::uuid,
       ('c7600000-0000-4000-8000-00000000000' || n)::uuid,'purchase',10000,
       'c7000000-0000-4000-8000-000000000002'
FROM generate_series(1,2) n;
INSERT INTO public.subsidy_item_filings(
  subsidy_item_id,filing_no,item_version,from_status,filed_by,snapshot,snapshot_sha256,operation_id
)
SELECT ('c7500000-0000-4000-8000-00000000000' || n)::uuid,1,1,'receipt_received',
  'c7000000-0000-4000-8000-000000000002','{"schema_version":1}'::jsonb,repeat('a',64),
  ('c7800000-0000-4000-8000-00000000000' || n)::uuid
FROM generate_series(1,2) n;
UPDATE public.system_config SET value='true' WHERE key='subsidy_linked_ledger_enabled';

-- Catalog and ACL contract.
SELECT is((SELECT count(*) FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname IN ('create_subsidy_grant','confirm_subsidy_grant',
    'cancel_subsidy_grant','complete_subsidy_grant_items','void_subsidy_grant')),5::bigint,
  'the five stage 7a public RPCs exist without overloads');
SELECT is((SELECT count(*) FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid=p.pronamespace
  WHERE n.nspname='public' AND p.proname='set_subsidy_status'),1::bigint,
  'there is exactly one set_subsidy_status overload');
SELECT ok(NOT has_table_privilege('authenticated','private.subsidy_grant_requests','SELECT')
  AND NOT has_table_privilege('service_role','private.subsidy_grant_requests','SELECT'),
  'create request storage has no API read access');
SELECT is((SELECT column_default FROM information_schema.columns WHERE table_schema='public'
  AND table_name='subsidy_items' AND column_name='grant_revision'),'0',
  'grant_revision defaults to zero');
SELECT is((SELECT count(*) FROM pg_catalog.pg_trigger WHERE tgrelid='public.subsidy_items'::regclass
  AND tgname='guard_subsidy_items_grant_revision'),1::bigint,
  'grant_revision is guarded against direct writes');
SELECT ok((SELECT p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
    AND pg_catalog.pg_get_userbyid(p.proowner)='postgres'
  FROM pg_catalog.pg_proc p WHERE p.oid='public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb)'::regprocedure),
  'create is postgres-owned SECURITY DEFINER with an empty search path');
SELECT is((SELECT count(*) FROM pg_catalog.pg_proc p
  WHERE p.oid IN (
    'public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb)'::regprocedure,
    'public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean)'::regprocedure,
    'public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean)'::regprocedure,
    'public.complete_subsidy_grant_items(jsonb,text,boolean)'::regprocedure,
    'public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean)'::regprocedure)
    AND p.prosecdef AND p.proconfig @> ARRAY['search_path=""']
    AND pg_catalog.pg_get_userbyid(p.proowner)='postgres'),5::bigint,
  'all five public grant RPCs are postgres-owned definers with empty search paths');
SELECT ok(EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
  WHERE conrelid='public.subsidy_items'::regclass AND conname='subsidy_items_grant_revision_check'
    AND pg_catalog.pg_get_constraintdef(oid) LIKE '%grant_revision%>= 0%'),
  'grant_revision has a nonnegative check constraint');
SELECT ok(
  has_function_privilege('authenticated','public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb)','EXECUTE')
  AND has_function_privilege('authenticated','public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean)','EXECUTE')
  AND has_function_privilege('authenticated','public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean)','EXECUTE')
  AND has_function_privilege('authenticated','public.complete_subsidy_grant_items(jsonb,text,boolean)','EXECUTE')
  AND has_function_privilege('authenticated','public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean)','EXECUTE')
  AND NOT has_function_privilege('anon','public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb)','EXECUTE')
  AND NOT has_function_privilege('anon','public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean)','EXECUTE')
  AND NOT has_function_privilege('anon','public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean)','EXECUTE')
  AND NOT has_function_privilege('anon','public.complete_subsidy_grant_items(jsonb,text,boolean)','EXECUTE')
  AND NOT has_function_privilege('anon','public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean)','EXECUTE')
  AND NOT has_function_privilege('service_role','public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb)','EXECUTE')
  AND NOT has_function_privilege('service_role','public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean)','EXECUTE')
  AND NOT has_function_privilege('service_role','public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean)','EXECUTE')
  AND NOT has_function_privilege('service_role','public.complete_subsidy_grant_items(jsonb,text,boolean)','EXECUTE')
  AND NOT has_function_privilege('service_role','public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean)','EXECUTE'),
  'only authenticated can execute the five public grant mutation RPCs');

SET LOCAL ROLE service_role;
SELECT throws_ok($$UPDATE public.subsidy_items SET grant_revision=grant_revision+1
  WHERE id='c7500000-0000-4000-8000-000000000001'$$,
  '42501','subsidy_grant_rpc_required','service_role cannot write grant_revision directly');
RESET ROLE;

-- The applicant cannot create grants; the same accountant can create and confirm.
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000001');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'))$$,
  '42501','subsidy_grant_permission_denied','applicant-only users cannot create grant income');

SELECT pg_temp.act('c7000000-0000-4000-8000-000000000005');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000027',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','Tier 7'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '42501','subsidy_grant_permission_denied','Tier 7 is denied even with the accounting role');
SELECT set_config('request.jwt.claims',jsonb_build_object('sub','c7000000-0000-4000-8000-000000000006',
  'role','authenticated','app_metadata',jsonb_build_object('must_change_password',true))::text,true);
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000027',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','Password pending'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '42501','subsidy_password_change_required','password-change-pending actor is denied');
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000007');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000027',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','Deleted profile'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '42501','subsidy_grant_permission_denied','deleted profiles cannot create grants');

SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT is((public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002')) ->> 'approval_status'),
  'pending','a same-user grant create records pending income');
SELECT is((SELECT count(*) FROM public.subsidy_item_links WHERE transaction_id='c7900000-0000-4000-8000-000000000001' AND role='grant'),
  2::bigint,'one income transaction can allocate across two same-group items');
SELECT is((SELECT sum(grant_revision) FROM public.subsidy_items WHERE id IN
  ('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002')),
  2::bigint,'create increments each item grant revision exactly once');
SELECT is((SELECT approval_status::text FROM public.transactions WHERE id='c7900000-0000-4000-8000-000000000001'),
  'pending','pending grant income is not received');
SELECT is((SELECT u.income::bigint FROM public.get_budget_usage(
  (SELECT year FROM public.fiscal_years WHERE is_current)) u
  WHERE u.accounting_group_id='c7300000-0000-4000-8000-000000000001'),
  0::bigint,'pending grant transactions do not enter budget income');

SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000010',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[]'::jsonb,pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_invalid_input','empty allocation arrays are rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000011',
  '{"date":"2026-12-09","amount":12000.5,"accounting_group_id":"c7300000-0000-4000-8000-000000000001",
    "financial_account_id":"c7700000-0000-4000-8000-000000000001","description":"支援課入金"}'::jsonb,
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":12000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_invalid_input','fractional yen input is rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000012',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":11000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_grant_allocation_mismatch','allocation sum must equal transaction amount');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000020',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','duplicate allocation'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_invalid_input','duplicate item IDs in allocations are rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000021',
  '{"date":"2026-12-09","amount":2147483648,"accounting_group_id":"c7300000-0000-4000-8000-000000000001",
    "financial_account_id":"c7700000-0000-4000-8000-000000000001","description":"overflow"}'::jsonb,
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":2147483648}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_invalid_input','amount above the positive integer yen limit is rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000022',
  '{"date":"2028-01-01","amount":1000,"accounting_group_id":"c7300000-0000-4000-8000-000000000001",
    "financial_account_id":"c7700000-0000-4000-8000-000000000001","description":"bad year"}'::jsonb,
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_grant_date_invalid','payment dates outside all configured fiscal years are rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000023',
  '{"date":"2026-12-09","amount":1000,"accounting_group_id":"c7300000-0000-4000-8000-000000000001",
    "financial_account_id":null,"description":"missing wallet"}'::jsonb,
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_grant_wallet_required','a missing wallet has its stable error');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000015',
  '{"date":"2026-12-09","amount":1000,"accounting_group_id":"c7300000-0000-4000-8000-000000000001",
    "financial_account_id":"c7700000-0000-4000-8000-000000000001","description":"入力","purchase_note":"not a grant field"}'::jsonb,
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'))$$,
  '22023','subsidy_invalid_input','purchase-only grant fields are rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000016',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','group mismatch'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000005","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000005'))$$,
  '22023','subsidy_invalid_input','cross-group allocations are rejected');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000017',
  jsonb_build_object('date','2026-03-31','amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000002',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','過年度入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000005","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000005'))$$,
  '42501','subsidy_past_year_denied','accounting role cannot create a past-year grant');
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000018',
  jsonb_build_object('date','2026-03-31','amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000002',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','過年度入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000005","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000005'))$$,
  '22023','subsidy_reason_required','admin past-year create requires an audit reason');
SELECT ok((public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000019',
  jsonb_build_object('date','2026-03-31','amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000002',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','過年度入金','reason','年度境界の遡及登録'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000005","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000005'))->'warnings' @> '["grant_past_year_change"]'::jsonb),
  'admin past-year create records the required warning');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000019',
  pg_temp.txv('c7900000-0000-4000-8000-000000000019'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000005","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000005'),'過年度確認',true,true)->>'reason_required'='true'
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000019',
    pg_temp.txv('c7900000-0000-4000-8000-000000000019'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000005","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000005'),'過年度確認',true,true)->>'can_execute'='true')),
  'past-FY confirm dry-run reports reason required even when supplied');
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');

-- Cancellation is a separate immutable-history operation and remains usable
-- while filing is locked. It leaves the original transaction and link intact.
SELECT is((public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000003',
  jsonb_build_object('date',current_date::text,'amount',2000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','取消テスト'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","allocated_amount":2000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'))->>'applied'),'true','a second pending grant can be created for an installment');
SELECT is((public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',false)->>'approval_status'),
  'rejected','pending grant cancellation rejects the transaction');
SELECT is((public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000003',
  jsonb_build_object('date',current_date::text,'amount',2000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','取消テスト'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","allocated_amount":2000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'))->>'replayed'),'true',
  'authorized create replay returns the original result after cancellation');
SELECT ok((SELECT amount=2000 AND date=current_date AND approval_status='rejected'
  FROM public.transactions WHERE id='c7900000-0000-4000-8000-000000000003')
  AND (SELECT count(*)=1 FROM public.subsidy_item_links WHERE transaction_id='c7900000-0000-4000-8000-000000000003')
  AND (SELECT grant_revision=2 FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000003'),
  'cancellation preserves core fields and links while bumping item revision');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'確認',true,false)$$,
  '22023','subsidy_grant_state_invalid','cancelled grant cannot be confirmed');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'確認',true,true)->>'can_execute'='false'
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000003',
    pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'確認',true,true)->'blockers')
    @> '[{"code":"subsidy_grant_state_invalid","field":null,"subsidy_item_id":null}]'::jsonb),
  'confirm dry-run reports an invalid transaction state as a blocker');
SELECT ok((public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',true)->>'can_execute'='false'
  AND (public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000003',
    pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',true)->'blockers')
    @> '[{"code":"subsidy_grant_state_invalid","field":null,"subsidy_item_id":null}]'::jsonb),
  'cancel dry-run reports a nonpending transaction as a blocker');
SELECT throws_ok($$SELECT public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',false)$$,
  '22023','subsidy_grant_state_invalid','executing cancel on a nonpending transaction raises its blocker');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
SELECT ok((public.void_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'記録誤り',true,true)->>'can_execute'='false'
  AND (public.void_subsidy_grant('c7900000-0000-4000-8000-000000000003',
    pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'記録誤り',true,true)->'blockers')
    @> '[{"code":"subsidy_grant_state_invalid","field":null,"subsidy_item_id":null}]'::jsonb),
  'void dry-run reports a nonreceived transaction as a blocker');
SELECT throws_ok($$SELECT public.void_subsidy_grant('c7900000-0000-4000-8000-000000000003',
  pg_temp.txv('c7900000-0000-4000-8000-000000000003'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'記録誤り',true,false)$$,
  '22023','subsidy_grant_state_invalid','executing void on a nonreceived transaction raises its blocker');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');

-- Confirm state and transaction-shape failures are dry-run blockers with the
-- same execution SQLSTATE. The pending grant remains available for cancellation.
SELECT public.create_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','state blocker test'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'));
RESET ROLE;
UPDATE public.subsidy_items SET status='approved'
WHERE id='c7500000-0000-4000-8000-000000000003';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,true)->>'can_execute'='false'
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
    pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,true)->'blockers')
    @> '[{"code":"subsidy_grant_item_not_submitted","field":null,"subsidy_item_id":null}]'::jsonb),
  'confirm dry-run reports an unsubmitted item as a blocker');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,false)$$,
  '42501','subsidy_grant_item_not_submitted','executing confirm on an unsubmitted item raises its blocker');
RESET ROLE;
ALTER TABLE public.subsidy_items DISABLE TRIGGER guard_subsidy_items_ledger_mode;
UPDATE public.subsidy_items SET status='receipt_submitted',filing_locked=false
WHERE id='c7500000-0000-4000-8000-000000000003';
ALTER TABLE public.subsidy_items ENABLE TRIGGER guard_subsidy_items_ledger_mode;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,true)->>'can_execute'='false'
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
    pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,true)->'blockers')
    @> '[{"code":"subsidy_grant_filing_required","field":null,"subsidy_item_id":null}]'::jsonb),
  'confirm dry-run reports missing filing lock as a blocker');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,false)$$,
  '42501','subsidy_grant_filing_required','executing confirm without filing lock raises its blocker');
RESET ROLE;
UPDATE public.transactions SET amount=1001
WHERE id='c7900000-0000-4000-8000-000000000006';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,true)->>'can_execute'='false'
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
    pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,true)->'blockers')
    @> '[{"code":"subsidy_grant_state_invalid","field":null,"subsidy_item_id":null}]'::jsonb),
  'confirm dry-run reports a malformed linked transaction shape as a blocker');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000003","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'状態確認',true,false)$$,
  '22023','subsidy_grant_state_invalid','executing confirm with malformed linked transaction shape raises its blocker');
RESET ROLE;
UPDATE public.transactions SET amount=1000
WHERE id='c7900000-0000-4000-8000-000000000006';
UPDATE public.subsidy_items SET filing_locked=true
WHERE id='c7500000-0000-4000-8000-000000000003';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT ok((public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),NULL,true)->>'reason_required'='true'
  AND (public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000006',
    pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),NULL,true)->'blockers')
    @> '[{"code":"subsidy_reason_required","field":"reason","subsidy_item_id":null}]'::jsonb),
  'current-FY cancel dry-run requires a reason even when none was supplied');
SELECT throws_ok($$SELECT public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),NULL,false)$$,
  '22023','subsidy_reason_required','executing current-FY cancel without its reason raises the blocker');
SELECT ok((public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',true)->>'reason_required'='true'
  AND (public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000006',
    pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',true)->>'can_execute'='true')),
  'current-FY cancel dry-run still reports the required reason after one is supplied');
SELECT is((public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000006',
  pg_temp.txv('c7900000-0000-4000-8000-000000000006'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000003'),'重複登録',false)->>'reason_required'),
  'true','executed cancel result reports its operation-level reason requirement');

-- Overpayment needs explicit acknowledgment and reason. Sibling installments
-- may be recorded independently but cannot complete the item while pending.
SELECT is((public.create_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  jsonb_build_object('date',current_date::text,'amount',9000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','過大入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","allocated_amount":9000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'))->>'applied'),'true','overpayment test grant is pending');
SELECT is((public.create_subsidy_grant('c7900000-0000-4000-8000-000000000005',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','分割追加'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'))->>'applied'),'true','a second same-item installment remains independent');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),NULL,false,true)->'blockers'
  @> '[{"code":"subsidy_grant_overpayment_confirmation_required","field":"overpayment_confirmed","subsidy_item_id":"c7500000-0000-4000-8000-000000000004"}]'::jsonb
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
    pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000004'),NULL,false,true)->>'reason_required'='true')),
  'dry-run identifies the required overpayment acknowledgment');
SELECT ok((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),'過大確認',true,true)->>'can_execute'='true'
  AND (public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
    pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000004'),'過大確認',true,true)->>'reason_required'='true')),
  'overpayment confirm dry-run keeps reason_required true after reason and acknowledgment are supplied');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),'過大確認',false,false)$$,
  '22023','subsidy_grant_overpayment_confirmation_required','overpayment cannot be confirmed without acknowledgment');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),NULL,true,false)$$,
  '22023','subsidy_reason_required','overpayment acknowledgment also requires a reason');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":true}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),'過大確認',true,false)$$,
  '42501','subsidy_grant_pending_completion_blocked','completion is blocked while a sibling grant is pending');
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000004'),
  '過大受領を照合済み',true)->>'can_execute'='false'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000004'),
    '過大受領を照合済み',true)->'blockers')
    @> '[{"code":"subsidy_grant_pending_completion_blocked","field":null,"subsidy_item_id":"c7500000-0000-4000-8000-000000000004"}]'::jsonb),
  'complete-existing dry-run reports a pending sibling as a blocker');
CREATE TEMP TABLE pr7_overpayment_confirmation ON COMMIT DROP AS
SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000004',
  pg_temp.txv('c7900000-0000-4000-8000-000000000004'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),'過大確認',true,false) AS result;
SELECT is((result->>'approval_status'),'received',
  'nonfinal overpayment is recorded accurately with acknowledgment')
FROM pr7_overpayment_confirmation;
SELECT is((result->>'reason_required'),'true',
  'executed confirm result reports its operation-level reason requirement')
FROM pr7_overpayment_confirmation;
SELECT is((public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000005',
  pg_temp.txv('c7900000-0000-4000-8000-000000000005'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000004","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000004'),'追加確認',true,false)->>'approval_status'),
  'received','second overpayment installment is counted independently');
CREATE TEMP TABLE pr7_overpayment_completion ON COMMIT DROP AS
SELECT public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000004'),
  '過大受領を照合済み',false) AS result;
SELECT ok((result->'warnings') @>
  '["grant_over_approved_amount","grant_over_purchase_total","grant_zero_additional_payment"]'::jsonb
  AND (pg_temp.agg('c7500000-0000-4000-8000-000000000004')->>'club_burden')='-10000',
  'completion preserves negative club burden without clamping or new income') FROM pr7_overpayment_completion;
SELECT is((result->>'reason_required'),'true',
  'successful complete-existing result reports its operation-level reason requirement')
FROM pr7_overpayment_completion;

SELECT ok((public.confirm_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":true},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,false,true)->>'reason_required'='true'
  AND (public.confirm_subsidy_grant(
    'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":true},
      {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
    NULL,false,true)->'blockers')
    @> '[{"code":"subsidy_reason_required","field":"reason","subsidy_item_id":"c7500000-0000-4000-8000-000000000001"}]'::jsonb),
  'short-final confirm dry-run requires a reason independently of warning count');
SELECT throws_ok($$SELECT public.confirm_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":true},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,false,false)$$,'22023','subsidy_reason_required',
  'executing short-final confirm without a reason raises its blocker');
SELECT ok((public.confirm_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":true},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '分割不足',false,true)->>'reason_required'='true'
  AND (public.confirm_subsidy_grant(
    'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
    '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":true},
      {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
    pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
      '分割不足',false,true)->>'can_execute'='true')),
  'short-final confirm keeps reason_required true after a reason is supplied');
SELECT is((public.confirm_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":false},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,false,true) ->> 'reason_required'),'false','nonfinal current-FY confirm does not require a reason');
SELECT is((public.confirm_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":false},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,false,true) ->> 'applied'),'false','confirm dry-run is a no-write preview');
SELECT is((SELECT approval_status::text FROM public.transactions WHERE id='c7900000-0000-4000-8000-000000000001'),
  'pending','confirm dry-run leaves transaction pending');
SELECT is((public.confirm_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","complete":false},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,false,false) ->> 'approval_status'),'received','the creating accountant may confirm the same grant');
SELECT is((SELECT u.income::bigint FROM public.get_budget_usage(
  (SELECT year FROM public.fiscal_years WHERE is_current)) u
  WHERE u.accounting_group_id='c7300000-0000-4000-8000-000000000001'),
  22000::bigint,'split allocation contributes the transaction amount once to budget income');
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000001'),
  'receipt_submitted','nonfinal confirmation leaves the item submitted');
SELECT is((pg_temp.agg('c7500000-0000-4000-8000-000000000001')->>'received_total'),
  '6000','received aggregate counts only confirmed allocation');
SELECT is((pg_temp.agg('c7500000-0000-4000-8000-000000000001')->>'pending_grant_total'),
  '0','confirmed grant is removed from pending total');

-- Complete only one selected item without recording duplicate income.
SELECT is((public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'),'分割入金で受領完了',false)->>'warnings')::jsonb,
  '["grant_short_final_payment","grant_zero_additional_payment"]'::jsonb,
  'short final receipt warns and complete-existing reports zero additional payment');
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000001'),
  'paid','complete-existing changes the selected item status');
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
  '再確認',true)->>'can_execute'='false'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
    '再確認',true)->'blockers')
    @> '[{"code":"subsidy_grant_item_not_submitted","field":null,"subsidy_item_id":null}]'::jsonb),
  'complete-existing dry-run reports a paid item as a blocker');
SELECT throws_ok($$SELECT public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'),'再確認',false)$$,
  '42501','subsidy_grant_item_not_submitted','executing complete-existing on a paid item raises its blocker');
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000002'),
  'receipt_submitted','unselected allocation stays submitted');

-- Paid -> submitted preserves received money; a second explicit completion is
-- required before an admin invalidates the mistaken grant confirmation.
SELECT is((public.set_subsidy_status('c7500000-0000-4000-8000-000000000001','paid',
  pg_temp.itemv('c7500000-0000-4000-8000-000000000001'),'receipt_submitted','資料修正',NULL,false,false)->'warnings')::jsonb
  ? 'transactions_preserved',true,'backward movement reports retained grant income');
SELECT is((pg_temp.agg('c7500000-0000-4000-8000-000000000001')->>'correction_in_progress'),
  'true','retained income on a non-paid item is correction-in-progress');
RESET ROLE;
ALTER TABLE public.subsidy_items DISABLE TRIGGER guard_subsidy_items_ledger_mode;
UPDATE public.subsidy_items SET filing_locked=false
WHERE id='c7500000-0000-4000-8000-000000000001';
ALTER TABLE public.subsidy_items ENABLE TRIGGER guard_subsidy_items_ledger_mode;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
  '再確認',true)->>'can_execute'='false'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
    '再確認',true)->'blockers')
    @> '[{"code":"subsidy_grant_filing_required","field":null,"subsidy_item_id":null}]'::jsonb),
  'complete-existing dry-run reports an unlocked filing as a blocker');
SELECT throws_ok($$SELECT public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'),'再確認',false)$$,
  '42501','subsidy_grant_filing_required','executing complete-existing without filing lock raises its blocker');
RESET ROLE;
UPDATE public.subsidy_items SET filing_locked=true
WHERE id='c7500000-0000-4000-8000-000000000001';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
  NULL,true)->>'reason_required'='true'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
    NULL,true)->'blockers')
    @> '[{"code":"subsidy_reason_required","field":"reason","subsidy_item_id":null}]'::jsonb),
  'complete-existing dry-run always requires a reason, including without input');
SELECT throws_ok($$SELECT public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'),NULL,false)$$,
  '22023','subsidy_reason_required','executing complete-existing without a reason raises its blocker');
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
  '再確認後に受領完了',true)->>'reason_required'='true'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
    '再確認後に受領完了',true)->>'can_execute'='true')),
  'complete-existing dry-run still requires a reason after one is supplied');
SELECT lives_ok($$SELECT public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'),'再確認後に受領完了',false)$$,
  'fresh explicit completion restores paid without another transaction');

SELECT ok((public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000001',
  pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '誤取消確認',true)->>'can_execute'='false'
  AND (public.cancel_subsidy_grant('c7900000-0000-4000-8000-000000000001',
    pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
    '誤取消確認',true)->'blockers')
    @> '[{"code":"subsidy_grant_state_invalid","field":null,"subsidy_item_id":null}]'::jsonb),
  'cancel dry-run reports an already-received transaction as a blocker');
SELECT throws_ok($$SELECT public.cancel_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '誤取消確認',false)$$,'22023','subsidy_grant_state_invalid',
  'executing cancel on a received transaction raises its blocker');

SELECT throws_ok($$SELECT public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '重複確認',true,false)$$,'42501','subsidy_grant_permission_denied','Q1 A invalidation is admin-only');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
SELECT ok((public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,true,true)->>'reason_required'='true'
  AND (public.void_subsidy_grant(
    'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
    NULL,true,true)->'blockers')
    @> '[{"code":"subsidy_reason_required","field":"reason","subsidy_item_id":null}]'::jsonb),
  'void dry-run requires its reason even when none was supplied');
SELECT throws_ok($$SELECT public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  NULL,true,false)$$,'22023','subsidy_reason_required','executing void without a reason raises its blocker');
SELECT ok((public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '記録誤り',false,true)->>'reason_required'='true'
  AND (public.void_subsidy_grant(
    'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
    '記録誤り',false,true)->'blockers')
    @> '[{"code":"subsidy_grant_recording_error_confirmation_required","field":"recording_error_confirmed","subsidy_item_id":null}]'::jsonb),
  'void dry-run reports its missing recording-error acknowledgment');
SELECT throws_ok($$SELECT public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '記録誤り',false,false)$$,'22023','subsidy_grant_recording_error_confirmation_required',
  'executing void without its acknowledgment raises the blocker');
RESET ROLE;
ALTER TABLE public.subsidy_items DISABLE TRIGGER guard_subsidy_items_ledger_mode;
UPDATE public.subsidy_items SET filing_locked=false
WHERE id='c7500000-0000-4000-8000-000000000002';
ALTER TABLE public.subsidy_items ENABLE TRIGGER guard_subsidy_items_ledger_mode;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
SELECT ok((public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '記録誤り',true,true)->>'can_execute'='false'
  AND (public.void_subsidy_grant(
    'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
    pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
    '記録誤り',true,true)->'blockers')
    @> '[{"code":"subsidy_grant_filing_required","field":null,"subsidy_item_id":null}]'::jsonb),
  'void dry-run reports a missing filing lock as a blocker');
SELECT throws_ok($$SELECT public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '記録誤り',true,false)$$,'42501','subsidy_grant_filing_required',
  'executing void without filing lock raises its blocker');
RESET ROLE;
UPDATE public.subsidy_items SET filing_locked=true
WHERE id='c7500000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
CREATE TEMP TABLE pr7_void_execution ON COMMIT DROP AS
SELECT public.void_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',pg_temp.txv('c7900000-0000-4000-8000-000000000001'),
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'),
  '重複確認',true,false) AS result;
SELECT ok((result->'warnings')::jsonb ? 'grant_confirmation_invalidated',
  'admin can invalidate a mistaken received grant with acknowledgment')
FROM pr7_void_execution;
SELECT is((result->>'reason_required'),'true',
  'executed void result reports its operation-level reason requirement')
FROM pr7_void_execution;
SELECT is((SELECT status::text FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000001'),
  'receipt_submitted','void reopens every paid item in the grant allocation');
SELECT is((pg_temp.agg('c7500000-0000-4000-8000-000000000001')->>'received_total'),
  '0','void removes grant income but keeps its link history');
SELECT is((pg_temp.agg('c7500000-0000-4000-8000-000000000001')->>'historical_grant_link_count'),
  '1','void leaves historical grant links intact');
SELECT is((SELECT u.income::bigint FROM public.get_budget_usage(
  (SELECT year FROM public.fiscal_years WHERE is_current)) u
  WHERE u.accounting_group_id='c7300000-0000-4000-8000-000000000001'),
  10000::bigint,'void removes only its received grant from budget income');
SELECT throws_ok($$SELECT public.set_subsidy_status('c7500000-0000-4000-8000-000000000001','receipt_submitted',
  pg_temp.itemv('c7500000-0000-4000-8000-000000000001'),'pending','編集',NULL,false,NULL)$$,
  '42501','subsidy_transition_consult_required','rejected grant history still blocks return to pending');
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
  '再確認',true)->>'can_execute'='false'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000001'),
    '再確認',true)->'blockers')
    @> '[{"code":"subsidy_grant_received_required","field":null,"subsidy_item_id":"c7500000-0000-4000-8000-000000000001"}]'::jsonb),
  'complete-existing dry-run blocks when no valid positive received grant remains');
SELECT throws_ok($$SELECT public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000001'),'再確認',false)$$,
  '42501','subsidy_grant_received_required','executing complete-existing without received grants raises its blocker');

-- A valid received installment cannot conceal malformed received history on
-- the same item. The consult blocker must leave every observable unchanged.
SELECT public.create_subsidy_grant('c7900000-0000-4000-8000-000000000008',
  jsonb_build_object('date',current_date::text,'amount',500,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','mixed history valid receipt'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000006","allocated_amount":500}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000006'));
SELECT public.confirm_subsidy_grant('c7900000-0000-4000-8000-000000000008',
  pg_temp.txv('c7900000-0000-4000-8000-000000000008'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000006","complete":false}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000006'),'入金照合',true,false);
RESET ROLE;
INSERT INTO public.transactions(id,date,amount,description,accounting_group_id,fiscal_year_id,
  financial_account_id,transaction_kind,approval_status,created_by,approved_by,approved_at,deleted_at)
SELECT 'c7900000-0000-4000-8000-000000000009',current_date,700,'deleted received history',
  'c7300000-0000-4000-8000-000000000001',fy.year,'c7700000-0000-4000-8000-000000000001',
  'income','received','c7000000-0000-4000-8000-000000000003',
  'c7000000-0000-4000-8000-000000000003',now(),now()
FROM public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_links(subsidy_item_id,transaction_id,role,allocated_amount,created_by)
VALUES ('c7500000-0000-4000-8000-000000000006','c7900000-0000-4000-8000-000000000009',
  'grant',700,'c7000000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
SELECT ok((pg_temp.agg('c7500000-0000-4000-8000-000000000006')->>'valid_received_count')='1'
  AND (pg_temp.agg('c7500000-0000-4000-8000-000000000006')->>'invalid_received_count')='1',
  'mixed-history fixture contains one valid and one invalid received grant');
CREATE TEMP TABLE pr7_mixed_history_before ON COMMIT DROP AS
SELECT si.status::text AS status,si.version,si.grant_revision,
  (SELECT count(*) FROM public.audit_logs a WHERE a.record_id IN (
    si.id::text,'c7900000-0000-4000-8000-000000000008','c7900000-0000-4000-8000-000000000009')) AS audit_count
FROM public.subsidy_items si WHERE si.id='c7500000-0000-4000-8000-000000000006';
SELECT ok((public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000006'),
  '履歴照合',true)->>'can_execute'='false'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000006'),
    '履歴照合',true)->>'reason_required'='true'
  AND (public.complete_subsidy_grant_items(pg_temp.exp('c7500000-0000-4000-8000-000000000006'),
    '履歴照合',true)->'blockers')
    @> '[{"code":"subsidy_transition_consult_required","field":null,"subsidy_item_id":"c7500000-0000-4000-8000-000000000006"}]'::jsonb)),
  'complete-existing dry-run consults on mixed valid and invalid received history');
SELECT throws_ok($$SELECT public.complete_subsidy_grant_items(
  pg_temp.exp('c7500000-0000-4000-8000-000000000006'),'履歴照合',false)$$,
  '42501','subsidy_transition_consult_required',
  'executing complete-existing with mixed received history raises the consult blocker');
SELECT is((SELECT si.status::text FROM public.subsidy_items si
  WHERE si.id='c7500000-0000-4000-8000-000000000006'),
  (SELECT status FROM pr7_mixed_history_before),'mixed-history blocker leaves status unchanged');
SELECT is((SELECT si.grant_revision FROM public.subsidy_items si
  WHERE si.id='c7500000-0000-4000-8000-000000000006'),
  (SELECT grant_revision FROM pr7_mixed_history_before),'mixed-history blocker leaves grant revision unchanged');
SELECT is((SELECT si.version FROM public.subsidy_items si
  WHERE si.id='c7500000-0000-4000-8000-000000000006'),
  (SELECT version FROM pr7_mixed_history_before),'mixed-history blocker leaves item version unchanged');
SELECT is((SELECT count(*) FROM public.audit_logs a WHERE a.record_id IN (
  'c7500000-0000-4000-8000-000000000006','c7900000-0000-4000-8000-000000000008',
  'c7900000-0000-4000-8000-000000000009')),
  (SELECT audit_count FROM pr7_mixed_history_before),'mixed-history blocker emits no audit rows');
RESET ROLE;

-- A successful create replay survives confirmation, void and a flag rollback;
-- expected versions are intentionally historical and excluded from the key.
UPDATE public.system_config SET value='false' WHERE key='subsidy_linked_ledger_enabled';
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000003');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'))$$,
  '55000','subsidy_grant_idempotency_conflict','a different actor cannot replay another creator''s request');
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000014',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','flag-off'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000002'))$$,
  '42501','subsidy_linked_feature_disabled','flag-off blocks a new create');
SELECT is((public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','支援課入金'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002')) ->> 'replayed'),
  'true','authorized replay remains available with feature flag false');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE source='db_rpc'
  AND record_id='c7900000-0000-4000-8000-000000000001'
  AND new_data -> '_rpc' ->> 'name' IN ('create_subsidy_grant','confirm_subsidy_grant','void_subsidy_grant')),
  3::bigint,'create, confirm and void each write one semantic transaction audit');

SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000001',
  jsonb_build_object('date',current_date::text,'amount',12000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','別内容'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000001","allocated_amount":6000},
    {"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":6000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000001','c7500000-0000-4000-8000-000000000002'))$$,
  '55000','subsidy_grant_idempotency_conflict','same actor cannot replay a UUID with a different business payload');

RESET ROLE;
INSERT INTO public.transactions(id,date,amount,description,accounting_group_id,fiscal_year_id,
  financial_account_id,transaction_kind,approval_status,created_by)
SELECT 'c7900000-0000-4000-8000-000000000025',current_date,100,'ordinary UUID collision',
  'c7300000-0000-4000-8000-000000000001',fy.year,'c7700000-0000-4000-8000-000000000001',
  'income','pending','c7000000-0000-4000-8000-000000000002'
FROM public.fiscal_years fy WHERE fy.is_current IS TRUE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000025',
  jsonb_build_object('date',current_date::text,'amount',1000,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','UUID collision'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":1000}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000002'))$$,
  '55000','subsidy_grant_idempotency_conflict','an existing ordinary transaction UUID cannot be reserved as a grant');

RESET ROLE;
UPDATE public.system_config SET value='true' WHERE key='subsidy_linked_ledger_enabled';
CREATE FUNCTION pg_temp.fail_grant_semantic_audit()
RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.source='db_rpc' AND NEW.new_data -> '_rpc' ->> 'name'='create_subsidy_grant' THEN
    RAISE EXCEPTION 'forced grant audit failure' USING ERRCODE='P0001';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER fail_grant_semantic_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.fail_grant_semantic_audit();
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c7000000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.create_subsidy_grant(
  'c7900000-0000-4000-8000-000000000026',
  jsonb_build_object('date',current_date::text,'amount',500,'accounting_group_id','c7300000-0000-4000-8000-000000000001',
    'financial_account_id','c7700000-0000-4000-8000-000000000001','description','audit failure'),
  '[{"subsidy_item_id":"c7500000-0000-4000-8000-000000000002","allocated_amount":500}]'::jsonb,
  pg_temp.exp('c7500000-0000-4000-8000-000000000002'))$$,
  'P0001','forced grant audit failure','semantic audit failure aborts grant creation');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE id='c7900000-0000-4000-8000-000000000026'),
  0::bigint,'audit failure rolls back the grant transaction');
SELECT is((SELECT count(*) FROM public.subsidy_item_links WHERE transaction_id='c7900000-0000-4000-8000-000000000026'),
  0::bigint,'audit failure rolls back grant links');
SELECT is((SELECT count(*) FROM private.subsidy_grant_requests WHERE transaction_id='c7900000-0000-4000-8000-000000000026'),
  0::bigint,'audit failure rolls back the idempotency record');
SELECT is((SELECT grant_revision FROM public.subsidy_items WHERE id='c7500000-0000-4000-8000-000000000002'),
  3,'audit failure rolls back the grant revision');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE record_id='c7900000-0000-4000-8000-000000000026'),
  0::bigint,'audit failure leaves no row or semantic audit records');
UPDATE public.system_config SET value='false' WHERE key='subsidy_linked_ledger_enabled';
SELECT * FROM finish();
ROLLBACK;
