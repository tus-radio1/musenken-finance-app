-- PR7 7a linked classifier: installment totals, grant-specific blockers and N2.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

CREATE FUNCTION pg_temp.act(p_user uuid)
RETURNS void LANGUAGE sql AS $$
  SELECT set_config('request.jwt.claims',jsonb_build_object('sub',p_user,'role','authenticated')::text,true);
$$;
CREATE FUNCTION pg_temp.itemv(p_id uuid)
RETURNS integer LANGUAGE sql SECURITY DEFINER AS $$ SELECT version FROM public.subsidy_items WHERE id=p_id; $$;

INSERT INTO auth.users(id,email) VALUES
 ('c8100000-0000-4000-8000-000000000001','pr7-n2-accounting@example.test'),
 ('c8100000-0000-4000-8000-000000000002','pr7-n2-applicant@example.test');
INSERT INTO public.profiles(id,name,student_number,grade) VALUES
 ('c8100000-0000-4000-8000-000000000001','PR7 N2 accounting','9981001',2),
 ('c8100000-0000-4000-8000-000000000002','PR7 N2 applicant','9981002',2);
INSERT INTO public.user_roles(user_id,role_id)
SELECT 'c8100000-0000-4000-8000-000000000001',r.id FROM public.roles r WHERE r.name='会計'
ON CONFLICT DO NOTHING;
INSERT INTO public.accounting_groups(id,name,type) VALUES
 ('c8300000-0000-4000-8000-000000000001','PR7 N2 group','general'),
 ('c8300000-0000-4000-8000-000000000002','PR7 N2 other group','general');
INSERT INTO public.financial_accounts(id,name,type,is_active,display_order) VALUES
 ('c8700000-0000-4000-8000-000000000001','PR7 N2 cash','cash',true,-8100);

INSERT INTO public.subsidy_items(
  id,category,term,expense_type,accounting_group_id,applicant_id,fiscal_year_id,name,
  requested_amount,approved_amount,justification,status,ledger_mode
)
SELECT ('c8500000-0000-4000-8000-00000000000'||n)::uuid,'activity',1,'equipment',
  'c8300000-0000-4000-8000-000000000001','c8100000-0000-4000-8000-000000000002',fy.year,
  'PR7 historical grant '||n,10000,8000,'historical grant test','approved','linked'
FROM generate_series(1,2) n CROSS JOIN public.fiscal_years fy WHERE fy.is_current IS TRUE;

INSERT INTO public.transactions(
  id,date,amount,description,accounting_group_id,fiscal_year_id,financial_account_id,transaction_kind,
  approval_status,created_by,rejected_reason,deleted_at
)
SELECT ('c8600000-0000-4000-8000-00000000000'||n)::uuid,current_date,5000,
  'PR7 historical grant '||n,'c8300000-0000-4000-8000-000000000001',fy.year,
  'c8700000-0000-4000-8000-000000000001','income',
  CASE WHEN n=1 THEN 'rejected'::public.approval_status ELSE 'pending'::public.approval_status END,
  'c8100000-0000-4000-8000-000000000001',
  CASE WHEN n=1 THEN 'mistaken historical entry' END,
  CASE WHEN n=2 THEN now() END
FROM generate_series(1,2) n CROSS JOIN public.fiscal_years fy WHERE fy.is_current IS TRUE;
INSERT INTO public.subsidy_item_links(subsidy_item_id,transaction_id,role,allocated_amount,created_by)
SELECT ('c8500000-0000-4000-8000-00000000000'||n)::uuid,
       ('c8600000-0000-4000-8000-00000000000'||n)::uuid,'grant',5000,
       'c8100000-0000-4000-8000-000000000001'
FROM generate_series(1,2) n;

SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c8100000-0000-4000-8000-000000000001');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000001','approved',1,
  'pending',NULL,NULL,true,NULL)->'linked'->>'grant_link_count'),'0',
  'rejected-only grant history is excluded from the live grant link count');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000001','approved',1,
  'pending',NULL,NULL,true,NULL)->'linked'->>'historical_grant_link_count'),'1',
  'rejected-only grant history remains in the all-history count');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000002','approved',1,
  'pending',NULL,NULL,true,NULL)->'linked'->>'grant_link_count'),'0',
  'deleted-only grant history is excluded from the live grant link count');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000002','approved',1,
  'pending',NULL,NULL,true,NULL)->'linked'->>'historical_grant_link_count'),'1',
  'deleted-only grant history remains in the all-history count');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000001','approved',1,
  'pending',NULL,NULL,true,NULL)->'can_execute'),'false',
  'N2 blocks return to pending when only rejected grant history remains');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000002','approved',1,
  'pending',NULL,NULL,true,NULL)->'can_execute'),'false',
  'N2 blocks return to pending when only deleted grant history remains');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000001','approved',1,
  'paid',NULL,NULL,true,NULL)->'blockers'->0->>'code'),'subsidy_grant_rpc_required',
  'status-only paid entry requires a grant operation');
SELECT is((public.set_subsidy_status('c8500000-0000-4000-8000-000000000001','approved',1,
  'receipt_submitted',NULL,NULL,true,NULL)->'linked'->>'received_total'),'0',
  'rejected-only links do not contribute received income');

-- A student edit can only target pending/approved. The status path above
-- refuses pending, so the pending-only content edit cannot be reached.
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT pg_temp.act('c8100000-0000-4000-8000-000000000002');
SELECT throws_ok($$SELECT public.update_own_subsidy_item(
  'c8500000-0000-4000-8000-000000000001','pending',
  '{"accounting_group_id":"c8300000-0000-4000-8000-000000000002"}'::jsonb)$$,
  'P0002',NULL,'applicant definer edit cannot reach the rejected-history pending route');
SELECT is((SELECT accounting_group_id::text FROM public.subsidy_items
  WHERE id='c8500000-0000-4000-8000-000000000001'),
  'c8300000-0000-4000-8000-000000000001','unreachable applicant route leaves the historical item group unchanged');
RESET ROLE;

-- The legacy classifier remains byte-stable; normalize CR before hashing.
SELECT is((SELECT pg_catalog.md5(pg_catalog.replace(p.prosrc,E'\r','')) FROM pg_catalog.pg_proc p
  WHERE p.oid='private.classify_subsidy_status(uuid,text,public.subsidy_status,public.subsidy_status,integer,boolean,text,integer,integer,integer,text,boolean,boolean)'::regprocedure),
  'a5cf095417e5b0d56e1a75ccd3a54595','the PR2 legacy classifier hash is line-ending normalized');
SELECT * FROM finish();
ROLLBACK;
