BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

INSERT INTO auth.users (id, email, raw_app_meta_data, raw_user_meta_data)
VALUES
  ('b6100000-0000-4000-8000-000000000001', 'rpc-accounting@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000002', 'rpc-admin@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000003', 'rpc-chair@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000004', 'rpc-member@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000005', 'rpc-target@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000006', 'rpc-applicant@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000007', 'rpc-other@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000008', 'rpc-provisioned@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000001","name":"Provisioned","student_number":"9960008","grade":1}}'::jsonb,
    '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000009', 'rpc-forged@example.test',
    '{}'::jsonb,
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000001","name":"Forged","student_number":"9960009","grade":1}}'::jsonb),
  ('b6100000-0000-4000-8000-000000000010', 'rpc-retire-target@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000011', 'rpc-vice@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000012', 'rpc-provisioning-rollback@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000001","name":"Missing role","student_number":"9960012","grade":1}}'::jsonb,
    '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000013', 'rpc-init-admin@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000002","name":"Init admin","student_number":"9960013","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000014', 'rpc-init-chair@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000003","name":"Init chair","student_number":"9960014","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000015', 'rpc-init-vice@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000011","name":"Init vice","student_number":"9960015","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000016', 'rpc-init-ordinary@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000004","name":"Init ordinary","student_number":"9960016","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000017', 'rpc-init-leader@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000007","name":"Init leader","student_number":"9960017","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000020', 'rpc-retire-admin@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000021', 'rpc-retire-chair@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000022', 'rpc-retire-vice@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000023', 'rpc-retire-alumni-existing@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000028', 'rpc-update-rollback@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000029', 'rpc-retire-rollback@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000030', 'rpc-init-rollback@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000001","name":"Init rollback","student_number":"9960030","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000031', 'rpc-init-search-path@example.test',
    '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000001","name":"Search path init","student_number":"9960031","grade":1}}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000032', 'rpc-update-search-path@example.test', '{}'::jsonb, '{}'::jsonb),
  ('b6100000-0000-4000-8000-000000000033', 'rpc-retire-search-path@example.test', '{}'::jsonb, '{}'::jsonb);
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('b6100000-0000-4000-8000-000000000001', 'RPC accounting', '9960001', 2),
  ('b6100000-0000-4000-8000-000000000002', 'RPC admin', '9960002', 2),
  ('b6100000-0000-4000-8000-000000000003', 'RPC chair', '9960003', 2),
  ('b6100000-0000-4000-8000-000000000004', 'RPC member', '9960004', 2),
  ('b6100000-0000-4000-8000-000000000005', 'RPC protected target', '9960005', 2),
  ('b6100000-0000-4000-8000-000000000006', 'RPC applicant', '9960006', 2),
  ('b6100000-0000-4000-8000-000000000007', 'RPC other', '9960007', 2),
  ('b6100000-0000-4000-8000-000000000010', 'RPC retirement target', '9960010', 2),
  ('b6100000-0000-4000-8000-000000000011', 'RPC vice', '9960011', 2),
  ('b6100000-0000-4000-8000-000000000020', 'Retire admin target', '9960020', 2),
  ('b6100000-0000-4000-8000-000000000021', 'Retire chair target', '9960021', 2),
  ('b6100000-0000-4000-8000-000000000022', 'Retire vice target', '9960022', 2),
  ('b6100000-0000-4000-8000-000000000023', 'Existing alumni target', '9960023', 2),
  ('b6100000-0000-4000-8000-000000000028', 'Update before rollback', '9960028', 2),
  ('b6100000-0000-4000-8000-000000000029', 'Retire before rollback', '9960029', 2),
  ('b6100000-0000-4000-8000-000000000032', 'Search path update', '9960032', 2),
  ('b6100000-0000-4000-8000-000000000033', 'Search path retire', '9960033', 2);
INSERT INTO public.accounting_groups (id, name, type, is_active) VALUES
  ('b6120000-0000-4000-8000-000000000001', 'RPC group', 'general', true),
  ('b6120000-0000-4000-8000-000000000002', 'RPC unrelated group', 'general', true),
  ('b6120000-0000-4000-8000-000000000003', 'RPC delete group', 'general', true),
  ('b6120000-0000-4000-8000-000000000004', 'RPC rollback delete group', 'general', true);
-- seed.sql now provides the required Tier 7 role definitions. Replace these
-- two global definitions with this test's stable IDs to keep RPC assertions deterministic.
DELETE FROM public.roles WHERE name IN ('仮部員', 'OB・OG') AND accounting_group_id IS NULL;
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('b6110000-0000-4000-8000-000000000001', '会計', 'accounting', NULL),
  ('b6110000-0000-4000-8000-000000000002', 'RPC Admin', 'admin', NULL),
  ('b6110000-0000-4000-8000-000000000003', '部長', 'general', NULL),
  ('b6110000-0000-4000-8000-000000000004', 'RPC general', 'general', NULL),
  ('b6110000-0000-4000-8000-000000000005', '仮部員', 'general', NULL),
  ('b6110000-0000-4000-8000-000000000006', 'OB・OG', 'general', NULL),
  ('b6110000-0000-4000-8000-000000000007', 'RPC group leader', 'leader', 'b6120000-0000-4000-8000-000000000001'),
  ('b6110000-0000-4000-8000-000000000008', '副部長', 'general', NULL),
  ('b6110000-0000-4000-8000-000000000009', 'RPC rollback role', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('b6100000-0000-4000-8000-000000000001', 'b6110000-0000-4000-8000-000000000001'),
  ('b6100000-0000-4000-8000-000000000002', 'b6110000-0000-4000-8000-000000000002'),
  ('b6100000-0000-4000-8000-000000000003', 'b6110000-0000-4000-8000-000000000003'),
  ('b6100000-0000-4000-8000-000000000004', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000005', 'b6110000-0000-4000-8000-000000000005'),
  ('b6100000-0000-4000-8000-000000000005', 'b6110000-0000-4000-8000-000000000002'),
  ('b6100000-0000-4000-8000-000000000010', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000007', 'b6110000-0000-4000-8000-000000000007'),
  ('b6100000-0000-4000-8000-000000000011', 'b6110000-0000-4000-8000-000000000008'),
  ('b6100000-0000-4000-8000-000000000020', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000021', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000022', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000023', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000023', 'b6110000-0000-4000-8000-000000000006'),
  ('b6100000-0000-4000-8000-000000000028', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000029', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000032', 'b6110000-0000-4000-8000-000000000004'),
  ('b6100000-0000-4000-8000-000000000033', 'b6110000-0000-4000-8000-000000000004');
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current) VALUES
  (2096, DATE '2096-04-01', DATE '2097-03-31', false);
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, income_type, date, accounting_group_id,
  applicant_id, fiscal_year_id, name, requested_amount, justification,
  evidence_url, status
) VALUES
  ('b6130000-0000-4000-8000-000000000001', 'activity', 1, 'equipment', 'expense', DATE '2026-04-01',
   'b6120000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000006', 2026,
   'RPC pending item', 100, 'Reason', 'legacy-evidence.pdf', 'pending'),
  ('b6130000-0000-4000-8000-000000000002', 'activity', 1, 'equipment', 'expense', DATE '2026-04-01',
   'b6120000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000006', 2026,
   'RPC approved item', 100, 'Reason', NULL, 'approved'),
  ('b6130000-0000-4000-8000-000000000003', 'activity', 1, 'equipment', 'expense', DATE '2026-04-01',
   'b6120000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000006', 2026,
   'RPC deleted item', 100, 'Reason', NULL, 'pending'),
  ('b6130000-0000-4000-8000-000000000004', 'activity', 1, 'equipment', 'expense', DATE '2026-04-01',
   'b6120000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000006', 2026,
   'RPC rejected item', 100, 'Reason', NULL, 'rejected'),
  ('b6130000-0000-4000-8000-000000000005', 'activity', 1, 'equipment', 'expense', DATE '2026-04-01',
   'b6120000-0000-4000-8000-000000000001', 'b6100000-0000-4000-8000-000000000006', 2026,
   'RPC legacy path item', 100, 'Reason', 'legacy-evidence.pdf', 'pending');
UPDATE public.subsidy_items SET deleted_at = now()
WHERE id = 'b6130000-0000-4000-8000-000000000003';

INSERT INTO public.budgets (id, accounting_group_id, fiscal_year_id, amount) VALUES
  ('b6140000-0000-4000-8000-000000000001', 'b6120000-0000-4000-8000-000000000003', 2026, 300),
  ('b6140000-0000-4000-8000-000000000002', 'b6120000-0000-4000-8000-000000000002', 2026, 400),
  ('b6140000-0000-4000-8000-000000000003', 'b6120000-0000-4000-8000-000000000003', 2096, 500),
  ('b6140000-0000-4000-8000-000000000004', 'b6120000-0000-4000-8000-000000000004', 2026, 600);
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, approval_status, financial_account_id, transaction_kind
) VALUES
  ('b6150000-0000-4000-8000-000000000001', DATE '2026-05-01', -30, 'RPC delete target',
   'b6120000-0000-4000-8000-000000000003', 2026, 'b6100000-0000-4000-8000-000000000006',
   'pending', (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'expense'),
  ('b6150000-0000-4000-8000-000000000002', DATE '2026-05-02', -40, 'RPC unrelated group',
   'b6120000-0000-4000-8000-000000000002', 2026, 'b6100000-0000-4000-8000-000000000006',
   'pending', (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'expense'),
  ('b6150000-0000-4000-8000-000000000003', DATE '2096-05-03', -50, 'RPC unrelated year',
   'b6120000-0000-4000-8000-000000000003', 2096, 'b6100000-0000-4000-8000-000000000006',
   'pending', (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'expense'),
  ('b6150000-0000-4000-8000-000000000004', DATE '2026-05-04', -60, 'RPC rollback transaction',
   'b6120000-0000-4000-8000-000000000004', 2026, 'b6100000-0000-4000-8000-000000000006',
   'pending', (SELECT id FROM public.financial_accounts WHERE name = '金庫' LIMIT 1), 'expense');

SELECT plan(210);

SELECT ok(
  has_function_privilege('authenticated', 'public.initialize_member(uuid,text,text,integer)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.update_member(uuid,text,text,integer,uuid[])', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.retire_member(uuid)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.upsert_budget(uuid,integer,integer,integer)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.create_fiscal_year_budgets(integer,jsonb)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.toggle_accounting_group_active(uuid,boolean)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.delete_group_year_data(uuid,integer)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.create_accounting_group(text,text,integer,integer,integer)', 'EXECUTE')
  AND has_function_privilege('authenticated', 'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)', 'EXECUTE'),
  'authenticated can execute each privileged mutation RPC'
);
SELECT ok(
  NOT has_function_privilege('anon', 'public.initialize_member(uuid,text,text,integer)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.initialize_member(uuid,text,text,integer)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.update_member(uuid,text,text,integer,uuid[])', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.update_member(uuid,text,text,integer,uuid[])', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.retire_member(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.retire_member(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.upsert_budget(uuid,integer,integer,integer)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.upsert_budget(uuid,integer,integer,integer)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.create_fiscal_year_budgets(integer,jsonb)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.create_fiscal_year_budgets(integer,jsonb)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.toggle_accounting_group_active(uuid,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.toggle_accounting_group_active(uuid,boolean)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.delete_group_year_data(uuid,integer)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.delete_group_year_data(uuid,integer)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.create_accounting_group(text,text,integer,integer,integer)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.create_accounting_group(text,text,integer,integer,integer)', 'EXECUTE')
  AND NOT has_function_privilege('anon', 'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)', 'EXECUTE'),
  'anon and service_role cannot execute any privileged mutation RPC'
);
SELECT ok(
  (SELECT pg_catalog.bool_and(pg_catalog.pg_get_userbyid(p.proowner) = 'postgres' AND p.prosecdef
      AND p.proconfig = ARRAY['search_path=""']::text[])
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid IN (
     'public.initialize_member(uuid,text,text,integer)'::regprocedure,
     'public.update_member(uuid,text,text,integer,uuid[])'::regprocedure,
     'public.retire_member(uuid)'::regprocedure,
     'public.upsert_budget(uuid,integer,integer,integer)'::regprocedure,
     'public.create_fiscal_year_budgets(integer,jsonb)'::regprocedure,
     'public.toggle_accounting_group_active(uuid,boolean)'::regprocedure,
     'public.delete_group_year_data(uuid,integer)'::regprocedure,
     'public.create_accounting_group(text,text,integer,integer,integer)'::regprocedure,
     'public.update_own_subsidy_item(uuid,public.subsidy_status,jsonb)'::regprocedure
   )),
  'all mutation RPCs are postgres-owned SECURITY DEFINER functions with an empty search_path'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(c.relowner) FROM pg_catalog.pg_class AS c
   WHERE c.oid = 'private.member_initializations'::regclass),
  'postgres', 'provisioning ledger is postgres-owned'
);
SELECT ok(
  NOT has_table_privilege('anon', 'private.member_initializations', 'SELECT')
  AND NOT has_table_privilege('authenticated', 'private.member_initializations', 'INSERT')
  AND NOT has_table_privilege('service_role', 'private.member_initializations', 'DELETE'),
  'API roles cannot access the provisioning ledger'
);

SET LOCAL ROLE authenticated;
SET LOCAL search_path = pg_catalog;
SELECT set_config('request.jwt.claims', '{"role":"authenticated"}', true);
DO $$
BEGIN
  PERFORM public.initialize_member('b6100000-0000-4000-8000-000000000008','Provisioned','9960008',1);
  PERFORM pg_catalog.set_config('test.rpc_pg_catalog_path', 'unexpected-success', true);
EXCEPTION WHEN SQLSTATE '42501' THEN
  PERFORM pg_catalog.set_config('test.rpc_pg_catalog_path', 'denied', true);
END;
$$;
SET LOCAL search_path = "$user", public, extensions;
SELECT is(current_setting('test.rpc_pg_catalog_path'), 'denied', 'initialize_member works with caller search_path pg_catalog and rejects missing uid');
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000005','Target','9960005',2,ARRAY[]::uuid[])$$, '42501', NULL, 'update_member rejects missing uid');
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000010')$$, '42501', NULL, 'retire_member rejects missing uid');
SELECT throws_ok($$SELECT public.upsert_budget('b6120000-0000-4000-8000-000000000001',1,2026,0)$$, '42501', NULL, 'upsert_budget rejects missing uid');
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2090,'[]'::jsonb)$$, '42501', NULL, 'create_fiscal_year_budgets rejects missing uid');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',false)$$, '42501', NULL, 'toggle_accounting_group_active rejects missing uid');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2026)$$, '42501', NULL, 'delete_group_year_data rejects missing uid');
SELECT throws_ok($$SELECT public.create_accounting_group('Missing uid','general')$$, '42501', NULL, 'create_accounting_group rejects missing uid');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{}'::jsonb)$$, '42501', NULL, 'update_own_subsidy_item rejects missing uid');

SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001","app_metadata":{"must_change_password":true}}', true);
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000008','Provisioned','9960008',1)$$, '42501', 'Password change required', 'initialize_member applies password gate first');
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000005','Target','9960005',2,ARRAY[]::uuid[])$$, '42501', 'Password change required', 'update_member applies password gate first');
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000010')$$, '42501', 'Password change required', 'retire_member applies password gate first');
SELECT throws_ok($$SELECT public.upsert_budget('b6120000-0000-4000-8000-000000000001',1,2026,0)$$, '42501', 'Password change required', 'upsert_budget applies password gate first');
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2090,'[]'::jsonb)$$, '42501', 'Password change required', 'create_fiscal_year_budgets applies password gate first');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',false)$$, '42501', 'Password change required', 'toggle_accounting_group_active applies password gate first');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2026)$$, '42501', 'Password change required', 'delete_group_year_data applies password gate first');
SELECT throws_ok($$SELECT public.create_accounting_group('Pending password','general')$$, '42501', 'Password change required', 'create_accounting_group applies password gate first');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{}'::jsonb)$$, '42501', 'Password change required', 'update_own_subsidy_item applies password gate first');

SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000004"}', true);
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000005','Denied','9960005',2,ARRAY['b6110000-0000-4000-8000-000000000005']::uuid[])$$, '42501', 'Member management permission required', 'ordinary member cannot update members');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000005','Denied','9960005',2,ARRAY['b6110000-0000-4000-8000-000000000005']::uuid[])$$, '42501', 'Protected role requires admin', 'accounting cannot remove unchanged protected admin assignment');
RESET ROLE;
SELECT is((SELECT name FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000005'), 'RPC protected target', 'denied role change does not update profile');
SET LOCAL ROLE authenticated;
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000005','Denied','9960005',2,ARRAY['e9990000-0000-4000-8000-000000000001']::uuid[])$$, '22023', 'Unknown role id', 'unknown requested role is rejected');
SELECT is(public.update_member('b6100000-0000-4000-8000-000000000005','Updated target','9960005',3,ARRAY['b6110000-0000-4000-8000-000000000002','b6110000-0000-4000-8000-000000000004','b6110000-0000-4000-8000-000000000004']::uuid[]),
  'b6100000-0000-4000-8000-000000000005'::uuid, 'manager can edit profile and keep protected role while deduplicating requested roles');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000005' AND role_id = 'b6110000-0000-4000-8000-000000000004'), 1::bigint, 'duplicate requested role ids create one assignment');
SELECT ok((SELECT count(*) = 1 FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000005' AND action = 'UPDATE' AND changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL), 'member RPC audit uses the actual operator JWT');
SELECT ok((SELECT count(*) = 3 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs
  WHERE (table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000005'
      AND action = 'UPDATE' AND new_data ->> 'name' = 'Updated target')
     OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000005'
      AND ((action = 'DELETE' AND old_data ->> 'role_id' = 'b6110000-0000-4000-8000-000000000005')
        OR (action = 'INSERT' AND new_data ->> 'role_id' = 'b6110000-0000-4000-8000-000000000004')))),
  'profile and every role row from update_member are attributed to the operator');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000002"}', true);
SELECT is(public.update_member('b6100000-0000-4000-8000-000000000010','Admin update','9960010',2,ARRAY['b6110000-0000-4000-8000-000000000004']::uuid[]), 'b6100000-0000-4000-8000-000000000010'::uuid, 'admin can update a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000003"}', true);
SELECT is(public.update_member('b6100000-0000-4000-8000-000000000010','Chair update','9960010',2,ARRAY['b6110000-0000-4000-8000-000000000004']::uuid[]), 'b6100000-0000-4000-8000-000000000010'::uuid, 'chair can update a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000011"}', true);
SELECT is(public.update_member('b6100000-0000-4000-8000-000000000010','Vice update','9960010',2,ARRAY['b6110000-0000-4000-8000-000000000004']::uuid[]), 'b6100000-0000-4000-8000-000000000010'::uuid, 'vice chair can update a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000007"}', true);
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000010','Denied','9960010',2,ARRAY['b6110000-0000-4000-8000-000000000004']::uuid[])$$, '42501', 'Member management permission required', 'group leader cannot update members');
RESET ROLE;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000005')$$, '42501', 'Protected member requires admin', 'accounting cannot retire protected target');
RESET ROLE;
UPDATE public.roles SET type = 'leader' WHERE id = 'b6110000-0000-4000-8000-000000000006';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000010')$$, '42501', 'Protected role requires admin', 'non-admin cannot assign a protected alumni role');
RESET ROLE;
UPDATE public.roles SET type = 'general' WHERE id = 'b6110000-0000-4000-8000-000000000006';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.retire_member('b6100000-0000-4000-8000-000000000010'), 'b6100000-0000-4000-8000-000000000010'::uuid, 'accounting can retire a delegable target');
RESET ROLE;
SELECT is((SELECT grade FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000010'), 0, 'retirement sets grade to zero');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000010' AND role_id = 'b6110000-0000-4000-8000-000000000006'), 1::bigint, 'retirement assigns alumni role');
SELECT ok((SELECT count(*) = 3 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs
  WHERE (table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000010'
      AND action = 'UPDATE' AND new_data ->> 'grade' = '0')
     OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000010'
      AND ((action = 'DELETE' AND old_data ->> 'role_id' = 'b6110000-0000-4000-8000-000000000004')
        OR (action = 'INSERT' AND new_data ->> 'role_id' = 'b6110000-0000-4000-8000-000000000006')))),
  'retirement profile and every role row are attributed to the operator');

SET LOCAL ROLE authenticated;
SELECT is(public.initialize_member('b6100000-0000-4000-8000-000000000008','Provisioned','9960008',1),
  'b6100000-0000-4000-8000-000000000008'::uuid, 'matching protected Auth metadata initializes a member');
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000008','Provisioned','9960008',1)$$, '42501', 'Member initialization is not available', 'initialization id can be consumed only once');
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000012','Wrong name','9960012',1)$$, '42501', 'Member provisioning binding is invalid', 'provisioning input must match protected Auth metadata');
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000009','Forged','9960009',1)$$, '42501', 'Member provisioning binding is invalid', 'forged user_metadata cannot provision a member');
RESET ROLE;
UPDATE auth.users
SET raw_app_meta_data = '{"audit_member_provisioning":{"actor_id":"b6100000-0000-4000-8000-000000000001","name":"Existing","student_number":"9960005","grade":1}}'::jsonb
WHERE id = 'b6100000-0000-4000-8000-000000000005';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000005','Existing','9960005',1)$$, '42501', 'Member initialization is not available', 'existing profile with a matching protected binding cannot be reinitialized');
RESET ROLE;
SELECT is((SELECT name FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000005'), 'Updated target', 'matching-binding reinitialization leaves the profile unchanged');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000005'), 2::bigint, 'matching-binding reinitialization leaves roles unchanged');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000008'), 1::bigint, 'initialization inserts the provisional role atomically');
SELECT ok((SELECT count(*) = 1 FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000008' AND changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL), 'initialized profile is attributed to the operator JWT');
SELECT ok((SELECT count(*) = 1 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE table_name = 'user_roles' AND action = 'INSERT' AND new_data ->> 'user_id' = 'b6100000-0000-4000-8000-000000000008'),
  'initialized provisional role is attributed to the operator JWT');
UPDATE public.roles SET name = 'Temporarily missing provisional role' WHERE id = 'b6110000-0000-4000-8000-000000000005';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000012','Missing role','9960012',1)$$, 'P0002', 'Provisional member role is missing or ambiguous', 'missing provisional role aborts initialization');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000012'), 0::bigint, 'missing provisional role leaves no profile');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000012'), 0::bigint, 'failed initialization leaves no profile audit row');
UPDATE public.roles SET name = '仮部員' WHERE id = 'b6110000-0000-4000-8000-000000000005';

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.upsert_budget('b6120000-0000-4000-8000-000000000001', 1000, 2026, 50) IS NOT NULL, true, 'accounting can update the current year budget');
SELECT throws_ok($$SELECT public.upsert_budget('b6120000-0000-4000-8000-000000000001',1000,2096,0)$$, '42501', 'Budget permission required', 'accounting cannot update a past budget');
SELECT throws_ok($$SELECT public.upsert_budget('b6120000-0000-4000-8000-000000000001',-1,2026,0)$$, '22023', 'Invalid budget input', 'negative budget amount is rejected');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000002"}', true);
SELECT is(public.upsert_budget('b6120000-0000-4000-8000-000000000001', 900, 2096, 0) IS NOT NULL, true, 'admin can update a past-year budget');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000003"}', true);
SELECT throws_ok($$SELECT public.upsert_budget('b6120000-0000-4000-8000-000000000001',1,2026,0)$$, '42501', 'Budget permission required', 'chair cannot update a budget');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000007"}', true);
SELECT throws_ok($$SELECT public.upsert_budget('b6120000-0000-4000-8000-000000000001',1,2026,0)$$, '42501', 'Budget permission required', 'group leader cannot update a budget');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.create_fiscal_year_budgets(2090, '[{"groupId":"b6120000-0000-4000-8000-000000000001","amount":500,"carryoverAmount":0},{"groupId":"b6120000-0000-4000-8000-000000000002","amount":200}]'::jsonb), 2090, 'accounting creates a fiscal year with its budget rows');
SELECT ok((SELECT count(*) = 2 AND pg_catalog.bool_and(al.changed_by = 'b6100000-0000-4000-8000-000000000001' AND al.actor_kind = 'user' AND al.source = 'db_trigger' AND al.actor_label IS NULL)
  FROM public.audit_logs AS al
  WHERE al.table_name = 'budgets' AND al.action = 'INSERT'
    AND al.record_id IN (SELECT b.id::text FROM public.budgets AS b WHERE b.fiscal_year_id = 2090)),
  'every budget row from fiscal-year creation is attributed to the operator');
SELECT ok((SELECT count(*) = 1 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2090' AND action = 'INSERT'),
  'fiscal-year creation audit is attributed to the operator');
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2090,'[]'::jsonb)$$, '23505', 'Fiscal year already exists', 'duplicate fiscal year rejected');
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2091,'[{"groupId":"b6120000-0000-4000-8000-000000000001","amount":1,"unexpected":true}]'::jsonb)$$, '22023', 'Unknown budget field', 'unknown budget fields rejected');
SELECT is(public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001', false), 'b6120000-0000-4000-8000-000000000001'::uuid, 'accounting toggles a group without a current-year restriction');
SELECT ok((SELECT count(*) = 1 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE table_name = 'accounting_groups' AND record_id = 'b6120000-0000-4000-8000-000000000001' AND action = 'UPDATE'),
  'group toggle audit is attributed to the operator');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000099',false)$$, 'P0002', 'Accounting group not found', 'group toggle reports a missing group');
SELECT ok(public.create_accounting_group('No budget group','general') IS NOT NULL, 'accounting creates a group without a budget');
SELECT ok((SELECT count(*) = 1 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE table_name = 'accounting_groups' AND action = 'INSERT' AND new_data ->> 'name' = 'No budget group'),
  'group creation audit is attributed to the operator');
SELECT throws_ok($$SELECT public.create_accounting_group('Past budget group','general',2096,1000,0)$$, '42501', 'Budget permission required', 'accounting cannot create a past-year group budget');
SELECT lives_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000099', 2026)$$, 'delete group year data succeeds with no matching rows');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2096)$$, '42501', 'Budget permission required', 'accounting cannot delete past-year group data');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2088)$$, 'P0002', 'Fiscal year not found', 'delete reports a missing fiscal year');
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2091,'[{"groupId":"b6120000-0000-4000-8000-000000000099","amount":1}]'::jsonb)$$, '23503', NULL, 'failed initial budget insert aborts fiscal year creation');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE year = 2091), 0::bigint, 'failed fiscal year workflow leaves no year row');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2091'), 0::bigint, 'failed fiscal year workflow leaves no audit row');
SELECT is((SELECT count(*) FROM public.audit_logs AS al WHERE al.table_name = 'budgets'
  AND al.record_id = (SELECT b.id::text FROM public.budgets AS b WHERE b.accounting_group_id = 'b6120000-0000-4000-8000-000000000001' AND b.fiscal_year_id = 2026)
  AND al.changed_by = 'b6100000-0000-4000-8000-000000000001' AND al.actor_kind = 'user' AND al.source = 'db_trigger' AND al.actor_label IS NULL), 1::bigint, 'budget RPC emits an operator-attributed audit row');

CREATE FUNCTION pg_temp.reject_optional_budget() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.amount IN (7777, 7778) THEN RAISE EXCEPTION 'test optional budget failure'; END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_optional_budget BEFORE INSERT ON public.budgets
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_optional_budget();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.create_accounting_group('Atomic budget failure','general',2026,7777,0)$$, 'P0001', 'test optional budget failure', 'optional budget failure aborts group creation');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.accounting_groups WHERE name = 'Atomic budget failure'), 0::bigint, 'group and optional budget commit atomically');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'accounting_groups' AND new_data ->> 'name' = 'Atomic budget failure'), 0::bigint, 'failed group workflow leaves no audit row');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2092,'[{"groupId":"b6120000-0000-4000-8000-000000000001","amount":7778}]'::jsonb)$$,
  'P0001', 'test optional budget failure', 'later budget insert failure aborts fiscal-year creation');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE year = 2092), 0::bigint, 'later fiscal-year budget failure rolls back the year row');
SELECT is((SELECT count(*) FROM public.budgets WHERE fiscal_year_id = 2092), 0::bigint, 'later fiscal-year budget failure leaves no budget rows');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2092'), 0::bigint, 'later fiscal-year budget failure rolls back its audit event');
DROP TRIGGER reject_optional_budget ON public.budgets;

-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'b6100000-0000-4000-8000-000000000006/receipt.pdf', NULL,
   '{"mimetype":"application/pdf","size":1}');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT is((public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001', 'pending', '{"name":"Pending update","remarks":null,"evidence_url":null}'::jsonb) ->> 'new_evidence_url'), NULL::text, 'owner pending update permits editable fields and nullable clears');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{"status":"approved"}'::jsonb)$$, '22023', 'Unsupported subsidy field', 'applicant cannot patch status');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{"term":4}'::jsonb)$$, '22023', 'Invalid subsidy term', 'invalid term rejected');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','approved','{"receipt_url":"b6100000-0000-4000-8000-000000000007/foreign.pdf"}'::jsonb)$$, 'P0002', 'Subsidy item is missing or stale', 'stale expected status rejected');
SELECT is((public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000002','approved','{"receipt_url":"b6100000-0000-4000-8000-000000000006/receipt.pdf","remarks":"received"}'::jsonb) ->> 'new_receipt_url'), 'b6100000-0000-4000-8000-000000000006/receipt.pdf', 'approved owner may change receipt and remarks');
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000002','approved','{"name":"not allowed"}'::jsonb)$$, '22023', 'Unsupported subsidy field', 'approved owner cannot patch pending fields');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000002"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{"remarks":"admin is not the owner"}'::jsonb)$$, '42501', 'Subsidy item owner required', 'admin cannot edit another applicant item');
RESET ROLE;
SELECT ok((SELECT count(*) = 1 FROM public.audit_logs WHERE table_name = 'subsidy_items' AND record_id = 'b6130000-0000-4000-8000-000000000002' AND changed_by = 'b6100000-0000-4000-8000-000000000006' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL), 'subsidy RPC audit uses owner JWT');
SELECT ok((SELECT count(*) = 1 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000006' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE table_name = 'subsidy_items' AND record_id = 'b6130000-0000-4000-8000-000000000001' AND action = 'UPDATE'),
  'pending subsidy update audit is attributed to its owner');

CREATE TEMP TABLE rpc_subsidy_snapshots (
  item_id uuid PRIMARY KEY,
  row_data jsonb NOT NULL,
  audit_count bigint NOT NULL
);
CREATE FUNCTION pg_temp.capture_subsidy_state(p_item_id uuid) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
  INSERT INTO pg_temp.rpc_subsidy_snapshots (item_id, row_data, audit_count)
  SELECT p_item_id, pg_catalog.to_jsonb(si),
    (SELECT pg_catalog.count(*) FROM public.audit_logs AS al
     WHERE al.table_name = 'subsidy_items' AND al.record_id = p_item_id::text)
  FROM public.subsidy_items AS si WHERE si.id = p_item_id
  ON CONFLICT (item_id) DO UPDATE SET row_data = EXCLUDED.row_data, audit_count = EXCLUDED.audit_count;
END;
$$;
CREATE FUNCTION pg_temp.subsidy_state_unchanged(p_item_id uuid) RETURNS boolean
LANGUAGE sql AS $$
  SELECT EXISTS (
    SELECT 1
    FROM pg_temp.rpc_subsidy_snapshots AS snapshot
    JOIN public.subsidy_items AS si ON si.id = snapshot.item_id
    WHERE snapshot.item_id = p_item_id
      AND pg_catalog.to_jsonb(si) = snapshot.row_data
      AND snapshot.audit_count = (
        SELECT pg_catalog.count(*) FROM public.audit_logs AS al
        WHERE al.table_name = 'subsidy_items' AND al.record_id = p_item_id::text
      )
  );
$$;

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000002');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000002','approved','{"receipt_url":"b6100000-0000-4000-8000-000000000007/foreign.pdf"}'::jsonb)$$,
  '42501', 'Receipt path is outside caller prefix', 'matching-status owner cannot set a foreign receipt path');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000002'), 'foreign receipt rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{"evidence_url":"b6100000-0000-4000-8000-000000000007/foreign.pdf"}'::jsonb)$$,
  '42501', 'Evidence path is outside caller prefix', 'matching-status owner cannot set a foreign evidence path');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000001'), 'foreign evidence rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000003');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000003','pending','{"remarks":"cannot edit deleted row"}'::jsonb)$$,
  'P0002', 'Subsidy item not found', 'deleted subsidy row cannot be updated');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000003'), 'deleted-row rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000004','rejected','{"remarks":"cannot edit rejected row"}'::jsonb)$$,
  '22023', 'Subsidy status is not applicant-editable', 'rejected subsidy row cannot be updated');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000004'), 'rejected-status rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT is((public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000005','pending','{"evidence_url":"legacy-evidence.pdf","name":"Legacy path retained"}'::jsonb) ->> 'new_evidence_url'),
  'legacy-evidence.pdf', 'unchanged legacy evidence path remains editable');
RESET ROLE;
SELECT ok((SELECT count(*) = 1 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000006' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE table_name = 'subsidy_items' AND record_id = 'b6130000-0000-4000-8000-000000000005' AND action = 'UPDATE'),
  'unchanged legacy path update is attributed to its owner');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','[]'::jsonb)$$,
  '22023', 'Invalid subsidy patch', 'array-shaped malformed patch is rejected');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000001'), 'malformed-patch rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending',NULL::jsonb)$$,
  '22023', 'Invalid subsidy patch', 'SQL NULL patch is rejected');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000001'), 'NULL-patch rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','null'::jsonb)$$,
  '22023', 'Invalid subsidy patch', 'JSON NULL patch is rejected');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000001'), 'JSON-NULL rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{"surprise":true}'::jsonb)$$,
  '22023', 'Unsupported subsidy field', 'unknown subsidy patch key is rejected');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000001'), 'unknown-key rejection leaves its row and audit count unchanged');

SELECT pg_temp.capture_subsidy_state('b6130000-0000-4000-8000-000000000001');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
SELECT throws_ok($$SELECT public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending','{"term":"2"}'::jsonb)$$,
  '22023', 'Invalid subsidy term', 'wrong-type subsidy patch value is rejected');
RESET ROLE;
SELECT ok(pg_temp.subsidy_state_unchanged('b6130000-0000-4000-8000-000000000001'), 'wrong-type rejection leaves its row and audit count unchanged');

CREATE FUNCTION pg_temp.reject_rpc_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.table_name = 'profiles' AND NEW.record_id = 'b6100000-0000-4000-8000-000000000005' THEN
    RAISE EXCEPTION 'test audit failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_rpc_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_rpc_audit();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000005','Audit rejected','9960005',4,ARRAY['b6110000-0000-4000-8000-000000000002','b6110000-0000-4000-8000-000000000004']::uuid[])$$, 'P0001', 'test audit failure', 'audit failure rolls back a multi-table member RPC');
RESET ROLE;
SELECT is((SELECT name FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000005'), 'Updated target', 'audit failure rolls back profile mutation');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000005'), 2::bigint, 'audit failure rolls back role mutations');
DROP TRIGGER reject_rpc_audit ON public.audit_logs;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000002"}', true);
SELECT is(public.initialize_member('b6100000-0000-4000-8000-000000000013','Init admin','9960013',1),
  'b6100000-0000-4000-8000-000000000013'::uuid, 'admin can initialize a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000003"}', true);
SELECT is(public.initialize_member('b6100000-0000-4000-8000-000000000014','Init chair','9960014',1),
  'b6100000-0000-4000-8000-000000000014'::uuid, 'chair can initialize a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000011"}', true);
SELECT is(public.initialize_member('b6100000-0000-4000-8000-000000000015','Init vice','9960015',1),
  'b6100000-0000-4000-8000-000000000015'::uuid, 'vice chair can initialize a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000004"}', true);
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000016','Init ordinary','9960016',1)$$,
  '42501', 'Member management permission required', 'ordinary member cannot initialize a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000007"}', true);
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000017','Init leader','9960017',1)$$,
  '42501', 'Member management permission required', 'group leader cannot initialize a member');
RESET ROLE;
SELECT ok((SELECT count(*) = 4 AND pg_catalog.bool_and(
    changed_by = CASE record_id
      WHEN 'b6100000-0000-4000-8000-000000000008' THEN 'b6100000-0000-4000-8000-000000000001'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000013' THEN 'b6100000-0000-4000-8000-000000000002'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000014' THEN 'b6100000-0000-4000-8000-000000000003'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000015' THEN 'b6100000-0000-4000-8000-000000000011'::uuid
    END
    AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs
  WHERE table_name = 'profiles' AND action = 'INSERT'
    AND record_id IN ('b6100000-0000-4000-8000-000000000008','b6100000-0000-4000-8000-000000000013',
      'b6100000-0000-4000-8000-000000000014','b6100000-0000-4000-8000-000000000015')),
  'every successful member initialization profile row uses its operator JWT');
SELECT ok((SELECT count(*) = 4 AND pg_catalog.bool_and(
    changed_by = CASE new_data ->> 'user_id'
      WHEN 'b6100000-0000-4000-8000-000000000008' THEN 'b6100000-0000-4000-8000-000000000001'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000013' THEN 'b6100000-0000-4000-8000-000000000002'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000014' THEN 'b6100000-0000-4000-8000-000000000003'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000015' THEN 'b6100000-0000-4000-8000-000000000011'::uuid
    END
    AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs
  WHERE table_name = 'user_roles' AND action = 'INSERT'
    AND new_data ->> 'user_id' IN ('b6100000-0000-4000-8000-000000000008','b6100000-0000-4000-8000-000000000013',
      'b6100000-0000-4000-8000-000000000014','b6100000-0000-4000-8000-000000000015')),
  'every provisional role row uses its initialization operator JWT');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000004"}', true);
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000020')$$,
  '42501', 'Member management permission required', 'ordinary member cannot retire a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000007"}', true);
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000020')$$,
  '42501', 'Member management permission required', 'group leader cannot retire a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000002"}', true);
SELECT is(public.retire_member('b6100000-0000-4000-8000-000000000020'), 'b6100000-0000-4000-8000-000000000020'::uuid, 'admin can retire a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000003"}', true);
SELECT is(public.retire_member('b6100000-0000-4000-8000-000000000021'), 'b6100000-0000-4000-8000-000000000021'::uuid, 'chair can retire a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000011"}', true);
SELECT is(public.retire_member('b6100000-0000-4000-8000-000000000022'), 'b6100000-0000-4000-8000-000000000022'::uuid, 'vice chair can retire a member');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.retire_member('b6100000-0000-4000-8000-000000000023'), 'b6100000-0000-4000-8000-000000000023'::uuid,
  'accounting can retire a member who already has the alumni assignment');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000023' AND role_id = 'b6110000-0000-4000-8000-000000000006'),
  1::bigint, 'retirement preserves one existing alumni assignment');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'user_roles' AND action = 'INSERT'
  AND new_data ->> 'user_id' = 'b6100000-0000-4000-8000-000000000023'
  AND changed_by = 'b6100000-0000-4000-8000-000000000001'), 0::bigint,
  'retirement with an existing alumni assignment emits no redundant role-insert audit');
SELECT ok((SELECT count(*) = 14 AND pg_catalog.bool_and(
    changed_by = CASE COALESCE(new_data ->> 'user_id', old_data ->> 'user_id')
      WHEN 'b6100000-0000-4000-8000-000000000010' THEN 'b6100000-0000-4000-8000-000000000001'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000020' THEN 'b6100000-0000-4000-8000-000000000002'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000021' THEN 'b6100000-0000-4000-8000-000000000003'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000022' THEN 'b6100000-0000-4000-8000-000000000011'::uuid
      WHEN 'b6100000-0000-4000-8000-000000000023' THEN 'b6100000-0000-4000-8000-000000000001'::uuid
    END
    AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs
  WHERE (
      table_name = 'profiles' AND action = 'UPDATE' AND new_data ->> 'grade' = '0'
      AND CASE record_id
        WHEN 'b6100000-0000-4000-8000-000000000010' THEN changed_by = 'b6100000-0000-4000-8000-000000000001'
        WHEN 'b6100000-0000-4000-8000-000000000020' THEN changed_by = 'b6100000-0000-4000-8000-000000000002'
        WHEN 'b6100000-0000-4000-8000-000000000021' THEN changed_by = 'b6100000-0000-4000-8000-000000000003'
        WHEN 'b6100000-0000-4000-8000-000000000022' THEN changed_by = 'b6100000-0000-4000-8000-000000000011'
        WHEN 'b6100000-0000-4000-8000-000000000023' THEN changed_by = 'b6100000-0000-4000-8000-000000000001'
        ELSE false
      END
    ) OR (
      table_name = 'user_roles'
      AND ((action = 'DELETE' AND old_data ->> 'role_id' = 'b6110000-0000-4000-8000-000000000004')
        OR (action = 'INSERT' AND new_data ->> 'role_id' = 'b6110000-0000-4000-8000-000000000006'))
      AND CASE COALESCE(new_data ->> 'user_id', old_data ->> 'user_id')
        WHEN 'b6100000-0000-4000-8000-000000000010' THEN changed_by = 'b6100000-0000-4000-8000-000000000001'
        WHEN 'b6100000-0000-4000-8000-000000000020' THEN changed_by = 'b6100000-0000-4000-8000-000000000002'
        WHEN 'b6100000-0000-4000-8000-000000000021' THEN changed_by = 'b6100000-0000-4000-8000-000000000003'
        WHEN 'b6100000-0000-4000-8000-000000000022' THEN changed_by = 'b6100000-0000-4000-8000-000000000011'
        WHEN 'b6100000-0000-4000-8000-000000000023' THEN changed_by = 'b6100000-0000-4000-8000-000000000001'
        ELSE false
      END
    )),
  'retire_member profile and role audit rows use each operator JWT');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000004"}', true);
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2094,'[]'::jsonb)$$, '42501', 'Fiscal year permission required', 'ordinary member cannot create a fiscal year');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',false)$$, '42501', 'Group management permission required', 'ordinary member cannot toggle a group');
SELECT throws_ok($$SELECT public.create_accounting_group('Denied group','general')$$, '42501', 'Group management permission required', 'ordinary member cannot create a group');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2026)$$, '42501', 'Group management permission required', 'ordinary member cannot delete group-year data');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000003"}', true);
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2094,'[]'::jsonb)$$, '42501', 'Fiscal year permission required', 'chair cannot create a fiscal year');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',false)$$, '42501', 'Group management permission required', 'chair cannot toggle a group');
SELECT throws_ok($$SELECT public.create_accounting_group('Denied group','general')$$, '42501', 'Group management permission required', 'chair cannot create a group');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2026)$$, '42501', 'Group management permission required', 'chair cannot delete group-year data');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000011"}', true);
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2094,'[]'::jsonb)$$, '42501', 'Fiscal year permission required', 'vice chair cannot create a fiscal year');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',false)$$, '42501', 'Group management permission required', 'vice chair cannot toggle a group');
SELECT throws_ok($$SELECT public.create_accounting_group('Denied group','general')$$, '42501', 'Group management permission required', 'vice chair cannot create a group');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2026)$$, '42501', 'Group management permission required', 'vice chair cannot delete group-year data');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000007"}', true);
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2094,'[]'::jsonb)$$, '42501', 'Fiscal year permission required', 'group leader cannot create a fiscal year');
SELECT throws_ok($$SELECT public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',false)$$, '42501', 'Group management permission required', 'group leader cannot toggle a group');
SELECT throws_ok($$SELECT public.create_accounting_group('Denied group','general')$$, '42501', 'Group management permission required', 'group leader cannot create a group');
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000001',2026)$$, '42501', 'Group management permission required', 'group leader cannot delete group-year data');
RESET ROLE;

CREATE FUNCTION pg_temp.reject_rpc_role_stage() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.user_id IN (
    'b6100000-0000-4000-8000-000000000028'::uuid,
    'b6100000-0000-4000-8000-000000000029'::uuid,
    'b6100000-0000-4000-8000-000000000030'::uuid
  ) THEN
    RAISE EXCEPTION 'test later role-stage failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_rpc_role_stage BEFORE INSERT ON public.user_roles
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_rpc_role_stage();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000002"}', true);
SELECT throws_ok($$SELECT public.update_member('b6100000-0000-4000-8000-000000000028','Update after rollback','9960028',3,ARRAY['b6110000-0000-4000-8000-000000000009']::uuid[])$$,
  'P0001', 'test later role-stage failure', 'role insert failure aborts update_member after profile and role stages begin');
RESET ROLE;
SELECT is((SELECT name FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000028'), 'Update before rollback', 'failed update_member restores the earlier profile write');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000028' AND role_id = 'b6110000-0000-4000-8000-000000000004'), 1::bigint, 'failed update_member restores the earlier role deletion');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.audit_logs WHERE changed_by = 'b6100000-0000-4000-8000-000000000002'
  AND ((table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000028')
    OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000028'))),
  'failed update_member removes all earlier-stage audit events');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000029')$$,
  'P0001', 'test later role-stage failure', 'role insert failure aborts retire_member after profile update');
RESET ROLE;
SELECT is((SELECT grade FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000029'), 2, 'failed retire_member restores the earlier grade update');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000029' AND role_id = 'b6110000-0000-4000-8000-000000000004'), 1::bigint, 'failed retire_member preserves the original role');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.audit_logs WHERE changed_by = 'b6100000-0000-4000-8000-000000000001'
  AND ((table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000029')
    OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000029'))),
  'failed retire_member removes its profile and role audit events');
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000030','Init rollback','9960030',1)$$,
  'P0001', 'test later role-stage failure', 'role insert failure aborts initialize_member after profile insert');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000030'), 0::bigint, 'failed initialize_member removes the earlier profile insert');
SELECT is((SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000030'), 0::bigint, 'failed initialize_member leaves no role row');
SELECT is((SELECT count(*) FROM private.member_initializations WHERE user_id = 'b6100000-0000-4000-8000-000000000030'), 0::bigint, 'failed initialize_member leaves no provisioning ledger entry');
SELECT ok(NOT EXISTS (SELECT 1 FROM public.audit_logs WHERE changed_by = 'b6100000-0000-4000-8000-000000000001'
  AND ((table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000030')
    OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000030'))),
  'failed initialize_member removes its earlier profile audit event');
DROP TRIGGER reject_rpc_role_stage ON public.user_roles;

CREATE FUNCTION pg_temp.reject_rpc_budget_delete() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF OLD.id = 'b6140000-0000-4000-8000-000000000004'::uuid THEN
    RAISE EXCEPTION 'test later budget-delete failure';
  END IF;
  RETURN OLD;
END;
$$;
CREATE TRIGGER reject_rpc_budget_delete BEFORE DELETE ON public.budgets
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_rpc_budget_delete();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000004',2026)$$,
  'P0001', 'test later budget-delete failure', 'budget deletion failure aborts after transaction deletion');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'b6150000-0000-4000-8000-000000000004'), 1::bigint, 'failed group-year deletion restores its earlier transaction delete');
SELECT is((SELECT count(*) FROM public.budgets WHERE id = 'b6140000-0000-4000-8000-000000000004'), 1::bigint, 'failed group-year deletion preserves the budget');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'b6150000-0000-4000-8000-000000000004' AND action = 'DELETE' AND changed_by = 'b6100000-0000-4000-8000-000000000001'),
  0::bigint, 'failed group-year deletion rolls back the earlier transaction audit event');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'budgets' AND record_id = 'b6140000-0000-4000-8000-000000000004' AND action = 'DELETE' AND changed_by = 'b6100000-0000-4000-8000-000000000001'),
  0::bigint, 'failed group-year deletion leaves no budget audit event');
DROP TRIGGER reject_rpc_budget_delete ON public.budgets;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT lives_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000003',2026)$$,
  'delete_group_year_data removes matching transaction and budget rows');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.transactions WHERE id = 'b6150000-0000-4000-8000-000000000001'), 0::bigint, 'matching transaction is deleted');
SELECT is((SELECT count(*) FROM public.budgets WHERE id = 'b6140000-0000-4000-8000-000000000001'), 0::bigint, 'matching budget is deleted');
SELECT is((SELECT count(*) FROM public.transactions WHERE id IN ('b6150000-0000-4000-8000-000000000002','b6150000-0000-4000-8000-000000000003')),
  2::bigint, 'transactions for unrelated groups and years survive');
SELECT is((SELECT count(*) FROM public.budgets WHERE id IN ('b6140000-0000-4000-8000-000000000002','b6140000-0000-4000-8000-000000000003')),
  2::bigint, 'budgets for unrelated groups and years survive');
SELECT ok((SELECT count(*) = 2 AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001' AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
  FROM public.audit_logs WHERE action = 'DELETE' AND ((table_name = 'transactions' AND record_id = 'b6150000-0000-4000-8000-000000000001')
    OR (table_name = 'budgets' AND record_id = 'b6140000-0000-4000-8000-000000000001'))),
  'both group-year deletion audit rows use the operator JWT');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SET LOCAL search_path = pg_catalog;
DO LANGUAGE plpgsql $body$
BEGIN
  PERFORM public.initialize_member('b6100000-0000-4000-8000-000000000031','Search path init','9960031',1);
  PERFORM public.update_member('b6100000-0000-4000-8000-000000000032','Search path updated','9960032',3,ARRAY['b6110000-0000-4000-8000-000000000004']::pg_catalog.uuid[]);
  PERFORM public.retire_member('b6100000-0000-4000-8000-000000000033');
  PERFORM public.upsert_budget('b6120000-0000-4000-8000-000000000002',1234,2026,0);
  PERFORM public.create_fiscal_year_budgets(2093,'[]'::pg_catalog.jsonb);
  PERFORM public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001',true);
  PERFORM public.delete_group_year_data('b6120000-0000-4000-8000-000000000099',2026);
  PERFORM public.create_accounting_group('PG catalog group','general');
  PERFORM pg_catalog.set_config('request.jwt.claims',
    '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000006"}', true);
  PERFORM public.update_own_subsidy_item('b6130000-0000-4000-8000-000000000001','pending',
    '{"remarks":"pg_catalog caller search path"}'::pg_catalog.jsonb);
  PERFORM pg_catalog.set_config('test.rpc_pg_catalog_path', 'passed', true);
EXCEPTION WHEN OTHERS THEN
  PERFORM pg_catalog.set_config('test.rpc_pg_catalog_path', 'failed:' || SQLSTATE || ':' || SQLERRM, true);
END;
$body$;
SET LOCAL search_path = "$user", public, extensions;
RESET ROLE;
SELECT is(current_setting('test.rpc_pg_catalog_path'), 'passed', 'each mutation RPC executes with caller search_path pg_catalog');



-- Idempotency and caller retry guarantees from #65.
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.update_member(
  'b6100000-0000-4000-8000-000000000005', 'Updated target', '9960005', 3,
  ARRAY['b6110000-0000-4000-8000-000000000002','b6110000-0000-4000-8000-000000000004']::uuid[]
), 'b6100000-0000-4000-8000-000000000005'::uuid,
  'update_member_repeat_has_no_audit_delta: first identical profile and role call succeeds');
RESET ROLE;
CREATE TEMP TABLE update_member_repeat_snapshot AS
SELECT pg_catalog.count(*) AS audit_count FROM public.audit_logs
WHERE (table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000005')
   OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000005');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.update_member(
  'b6100000-0000-4000-8000-000000000005', 'Updated target', '9960005', 3,
  ARRAY['b6110000-0000-4000-8000-000000000002','b6110000-0000-4000-8000-000000000004']::uuid[]
), 'b6100000-0000-4000-8000-000000000005'::uuid,
  'update_member_repeat_has_no_audit_delta: repeated call succeeds');
RESET ROLE;
SELECT ok(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE (table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000005')
      OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000005'))
      = (SELECT audit_count FROM update_member_repeat_snapshot)
  AND (SELECT count(*) FROM public.user_roles WHERE user_id = 'b6100000-0000-4000-8000-000000000005') = 2
  AND (SELECT name = 'Updated target' AND student_number = '9960005' AND grade = 3
       FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000005'),
  'update_member_repeat_has_no_audit_delta: profile, roles, and audit rows are unchanged'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT lives_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000010')$$,
  'retire_member_repeat_has_no_audit_delta: first repeat retirement succeeds');
RESET ROLE;
CREATE TEMP TABLE retire_member_repeat_snapshot AS
SELECT pg_catalog.count(*) AS audit_count FROM public.audit_logs
WHERE (table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000010')
   OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000010');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT lives_ok($$SELECT public.retire_member('b6100000-0000-4000-8000-000000000010')$$,
  'retire_member_repeat_has_no_audit_delta: second repeat retirement succeeds');
RESET ROLE;
SELECT ok(
  (SELECT grade = 0 FROM public.profiles WHERE id = 'b6100000-0000-4000-8000-000000000010')
  AND (SELECT count(*) = 1 FROM public.user_roles
       WHERE user_id = 'b6100000-0000-4000-8000-000000000010'
         AND role_id = 'b6110000-0000-4000-8000-000000000006')
  AND (SELECT pg_catalog.count(*) FROM public.audit_logs
       WHERE (table_name = 'profiles' AND record_id = 'b6100000-0000-4000-8000-000000000010')
          OR (table_name = 'user_roles' AND COALESCE(new_data ->> 'user_id', old_data ->> 'user_id') = 'b6100000-0000-4000-8000-000000000010'))
      = (SELECT audit_count FROM retire_member_repeat_snapshot),
  'retire_member_repeat_has_no_audit_delta: grade, one alumni assignment, and audits are unchanged'
);

RESET ROLE;
CREATE TEMP TABLE initialize_member_replay_snapshot AS
SELECT p.id, p.name, p.student_number, p.grade,
       (SELECT pg_catalog.count(*) FROM public.user_roles AS ur WHERE ur.user_id = p.id) AS role_count,
       (SELECT pg_catalog.count(*) FROM private.member_initializations AS mi WHERE mi.user_id = p.id) AS marker_count,
       (SELECT pg_catalog.count(*) FROM public.audit_logs AS al
        WHERE (al.table_name = 'profiles' AND al.record_id = p.id::text)
           OR (al.table_name = 'user_roles'
               AND COALESCE(al.new_data ->> 'user_id', al.old_data ->> 'user_id') = p.id::text)) AS audit_count
FROM public.profiles AS p WHERE p.id = 'b6100000-0000-4000-8000-000000000008';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.initialize_member('b6100000-0000-4000-8000-000000000008','Provisioned','9960008',1)$$,
  '42501', 'Member initialization is not available',
  'initialize_member_replay_is_rejected_without_writes: initialized Auth identity cannot replay');
RESET ROLE;
SELECT ok(
  (SELECT p.name = before.name AND p.student_number = before.student_number AND p.grade = before.grade
          AND (SELECT pg_catalog.count(*) FROM public.user_roles AS ur WHERE ur.user_id = p.id) = before.role_count
          AND (SELECT pg_catalog.count(*) FROM private.member_initializations AS mi WHERE mi.user_id = p.id) = before.marker_count
          AND (SELECT pg_catalog.count(*) FROM public.audit_logs AS al
               WHERE (al.table_name = 'profiles' AND al.record_id = p.id::text)
                  OR (al.table_name = 'user_roles'
                      AND COALESCE(al.new_data ->> 'user_id', al.old_data ->> 'user_id') = p.id::text)) = before.audit_count
   FROM public.profiles AS p CROSS JOIN initialize_member_replay_snapshot AS before
   WHERE p.id = before.id),
  'initialize_member_replay_is_rejected_without_writes: profile, roles, marker, and audits remain unchanged'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.upsert_budget('b6120000-0000-4000-8000-000000000001', 1234, 2026, 0) IS NOT NULL,
  true, 'budget_upsert_repeat_has_no_audit_delta: first identical budget call succeeds');
RESET ROLE;
CREATE TEMP TABLE budget_upsert_repeat_snapshot AS
SELECT b.id, b.amount, b.carryover_amount,
       (SELECT pg_catalog.count(*) FROM public.audit_logs AS al
        WHERE al.table_name = 'budgets' AND al.record_id = b.id::text) AS audit_count
FROM public.budgets AS b
WHERE b.accounting_group_id = 'b6120000-0000-4000-8000-000000000001' AND b.fiscal_year_id = 2026;
GRANT SELECT ON budget_upsert_repeat_snapshot TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.upsert_budget('b6120000-0000-4000-8000-000000000001', 1234, 2026, 0),
  (SELECT id FROM budget_upsert_repeat_snapshot),
  'budget_upsert_repeat_has_no_audit_delta: repeat returns the same budget ID');
RESET ROLE;
SELECT ok(
  (SELECT pg_catalog.count(*) FROM public.budgets
   WHERE accounting_group_id = 'b6120000-0000-4000-8000-000000000001' AND fiscal_year_id = 2026) = 1
  AND (SELECT b.amount = before.amount AND b.carryover_amount = before.carryover_amount
          AND (SELECT pg_catalog.count(*) FROM public.audit_logs AS al
               WHERE al.table_name = 'budgets' AND al.record_id = b.id::text) = before.audit_count
       FROM public.budgets AS b CROSS JOIN budget_upsert_repeat_snapshot AS before WHERE b.id = before.id),
  'budget_upsert_repeat_has_no_audit_delta: one unchanged budget row has no audit delta'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001', true),
  'b6120000-0000-4000-8000-000000000001'::uuid,
  'group_toggle_repeat_has_no_audit_delta: first same-state toggle succeeds');
RESET ROLE;
CREATE TEMP TABLE group_toggle_repeat_snapshot AS
SELECT pg_catalog.count(*) AS audit_count FROM public.audit_logs
WHERE table_name = 'accounting_groups' AND record_id = 'b6120000-0000-4000-8000-000000000001';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.toggle_accounting_group_active('b6120000-0000-4000-8000-000000000001', true),
  'b6120000-0000-4000-8000-000000000001'::uuid,
  'group_toggle_repeat_has_no_audit_delta: repeated same-state toggle succeeds');
RESET ROLE;
SELECT ok(
  (SELECT is_active FROM public.accounting_groups WHERE id = 'b6120000-0000-4000-8000-000000000001')
  AND (SELECT pg_catalog.count(*) FROM public.audit_logs
       WHERE table_name = 'accounting_groups' AND record_id = 'b6120000-0000-4000-8000-000000000001')
      = (SELECT audit_count FROM group_toggle_repeat_snapshot),
  'group_toggle_repeat_has_no_audit_delta: state and audit count are unchanged'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT lives_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000004',2026)$$,
  'group_year_delete_repeat_has_no_audit_delta: first group-year delete succeeds');
RESET ROLE;
CREATE TEMP TABLE group_year_delete_repeat_snapshot AS
SELECT pg_catalog.count(*) AS audit_count FROM public.audit_logs
WHERE (table_name = 'transactions' AND record_id = 'b6150000-0000-4000-8000-000000000004')
   OR (table_name = 'budgets' AND record_id = 'b6140000-0000-4000-8000-000000000004');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT lives_ok($$SELECT public.delete_group_year_data('b6120000-0000-4000-8000-000000000004',2026)$$,
  'group_year_delete_repeat_has_no_audit_delta: second group-year delete succeeds');
RESET ROLE;
SELECT ok(
  (SELECT count(*) FROM public.transactions WHERE id = 'b6150000-0000-4000-8000-000000000004') = 0
  AND (SELECT count(*) FROM public.budgets WHERE id = 'b6140000-0000-4000-8000-000000000004') = 0
  AND (SELECT pg_catalog.count(*) FROM public.audit_logs
       WHERE (table_name = 'transactions' AND record_id = 'b6150000-0000-4000-8000-000000000004')
          OR (table_name = 'budgets' AND record_id = 'b6140000-0000-4000-8000-000000000004'))
      = (SELECT audit_count FROM group_year_delete_repeat_snapshot),
  'group_year_delete_repeat_has_no_audit_delta: rows stay deleted with no audit delta'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.create_accounting_group('Independent group calls', 'general') IS NOT NULL,
  true, 'group_creation_is_not_an_idempotent_upsert: first independent creation succeeds');
RESET ROLE;
CREATE TEMP TABLE group_creation_first_snapshot AS
SELECT pg_catalog.count(*) AS audit_count
FROM public.audit_logs
WHERE table_name = 'accounting_groups' AND action = 'INSERT'
  AND new_data ->> 'name' = 'Independent group calls';
UPDATE public.accounting_groups
SET name = 'Independent group calls archived'
WHERE name = 'Independent group calls';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.create_accounting_group('Independent group calls', 'general') IS NOT NULL,
  true, 'group_creation_is_not_an_idempotent_upsert: the same independent call creates another row after the unique name is released');
RESET ROLE;
SELECT ok(
  (SELECT pg_catalog.count(*) = (SELECT audit_count + 1 FROM group_creation_first_snapshot)
          AND pg_catalog.count(DISTINCT record_id) = 2
          AND pg_catalog.bool_and(changed_by = 'b6100000-0000-4000-8000-000000000001'
            AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL)
   FROM public.audit_logs
   WHERE table_name = 'accounting_groups' AND action = 'INSERT'
     AND new_data ->> 'name' = 'Independent group calls'),
  'group_creation_is_not_an_idempotent_upsert: identical calls create distinct IDs with operator audit'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.create_fiscal_year_budgets(2090,'[]'::jsonb)$$,
  '23505', 'Fiscal year already exists', 'fiscal_year_creation_replay_is_rejected_without_writes: existing year replay is rejected');
RESET ROLE;
SELECT is((SELECT count(*) FROM public.fiscal_years WHERE year = 2090), 1::bigint,
  'fiscal_year_creation_replay_is_rejected_without_writes: exactly one fiscal-year row remains');
SELECT is((SELECT count(*) FROM public.budgets WHERE fiscal_year_id = 2090), 2::bigint,
  'fiscal_year_creation_replay_is_rejected_without_writes: original budget rows remain');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'fiscal_years' AND record_id = '2090' AND action = 'INSERT'),
  1::bigint, 'fiscal_year_creation_replay_is_rejected_without_writes: no extra year audit is added');

-- The seeded current-year row is replaced only after all earlier 2026 fixtures have been exercised.
CREATE TEMP TABLE late_year_test_clock AS
SELECT (pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date AS today,
       CASE WHEN pg_catalog.date_part('month', pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo') < 4
            THEN pg_catalog.date_part('year', pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::integer - 1
            ELSE pg_catalog.date_part('year', pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::integer
       END AS fiscal_year;
GRANT SELECT ON late_year_test_clock TO authenticated;
DELETE FROM public.transactions WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock)
  OR subsidy_item_id IN (SELECT id FROM public.subsidy_items WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock));
DELETE FROM public.subsidy_items WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock);
DELETE FROM public.budgets WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock);
DELETE FROM public.fiscal_years WHERE year = (SELECT fiscal_year FROM late_year_test_clock);
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
SELECT 2098, today - 30, today - 1, true FROM late_year_test_clock;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
SELECT 2087, today, today, false FROM late_year_test_clock;
CREATE TEMP TABLE late_year_overlap_audit_snapshot AS
SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
       source, actor_kind, actor_label, operation_id FROM public.audit_logs;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok(
  $$SELECT public.create_fiscal_year_budgets(
    (SELECT fiscal_year FROM late_year_test_clock),
    '[{"groupId":"b6120000-0000-4000-8000-000000000001","amount":500}]'::jsonb
  )$$,
  '22023', NULL, 'late_creation_rejects_overlap: applicable period overlap is rejected');
RESET ROLE;
SELECT ok(
  NOT EXISTS (SELECT 1 FROM public.fiscal_years WHERE year = (SELECT fiscal_year FROM late_year_test_clock))
  AND NOT EXISTS (SELECT 1 FROM public.budgets WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock))
  AND (SELECT is_current FROM public.fiscal_years WHERE year = 2098)
  AND NOT EXISTS (
    (SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM public.audit_logs
     EXCEPT SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM late_year_overlap_audit_snapshot)
    UNION ALL
    (SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM late_year_overlap_audit_snapshot
     EXCEPT SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM public.audit_logs)
  ),
  'late_creation_rejects_overlap: year, budget, flags, and audit rows roll back'
);
DELETE FROM public.fiscal_years WHERE year = 2087;
CREATE FUNCTION pg_temp.reject_late_year_budget() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.amount = 7780 THEN RAISE EXCEPTION 'forced late fiscal budget failure'; END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_late_year_budget BEFORE INSERT ON public.budgets
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_late_year_budget();
CREATE TEMP TABLE late_year_budget_audit_snapshot AS
SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
       source, actor_kind, actor_label, operation_id FROM public.audit_logs;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok(
  $$SELECT public.create_fiscal_year_budgets(
    (SELECT fiscal_year FROM late_year_test_clock),
    '[{"groupId":"b6120000-0000-4000-8000-000000000001","amount":7780}]'::jsonb
  )$$,
  'P0001', 'forced late fiscal budget failure',
  'late_creation_budget_failure_rolls_back_switch: later budget failure propagates');
RESET ROLE;
SELECT ok(
  NOT EXISTS (SELECT 1 FROM public.fiscal_years WHERE year = (SELECT fiscal_year FROM late_year_test_clock))
  AND NOT EXISTS (SELECT 1 FROM public.budgets WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock))
  AND (SELECT is_current FROM public.fiscal_years WHERE year = 2098)
  AND NOT EXISTS (
    (SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM public.audit_logs
     EXCEPT SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM late_year_budget_audit_snapshot)
    UNION ALL
    (SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM late_year_budget_audit_snapshot
     EXCEPT SELECT id, table_name, record_id, action, old_data, new_data, changed_by, changed_at,
            source, actor_kind, actor_label, operation_id FROM public.audit_logs)
  ),
  'late_creation_budget_failure_rolls_back_switch: no year, budget, flag, or audit change remains'
);
DROP TRIGGER reject_late_year_budget ON public.budgets;
CREATE TEMP TABLE late_year_switch_audit_snapshot AS
SELECT id FROM public.audit_logs;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.create_fiscal_year_budgets(
  (SELECT fiscal_year FROM late_year_test_clock),
  '[{"groupId":"b6120000-0000-4000-8000-000000000001","amount":7781}]'::jsonb
), (SELECT fiscal_year FROM late_year_test_clock),
  'late_year_creation_switches_with_operator: applicable year creation succeeds');
RESET ROLE;
SELECT ok(
  NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2098)
  AND (SELECT is_current FROM public.fiscal_years WHERE year = (SELECT fiscal_year FROM late_year_test_clock)),
  'late_year_creation_switches_with_operator: old current is demoted and created year is promoted'
);
SELECT ok(
  (SELECT pg_catalog.count(*) = 4 AND pg_catalog.bool_and(
    changed_by = 'b6100000-0000-4000-8000-000000000001'::uuid
    AND actor_kind = 'user' AND source = 'db_trigger' AND actor_label IS NULL
  ) FROM public.audit_logs
   WHERE id NOT IN (SELECT id FROM late_year_switch_audit_snapshot)
     AND table_name IN ('fiscal_years', 'budgets')),
  'late_year_creation_switches_with_operator: all four resulting audit rows use the operator'
);
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT is(public.create_fiscal_year_budgets(2025, '[]'::jsonb), 2025,
  'non_applicable_year_creation_does_not_switch: historical year creation succeeds');
SELECT is(public.create_fiscal_year_budgets(2100, '[]'::jsonb), 2100,
  'non_applicable_year_creation_does_not_switch: future year creation succeeds');
RESET ROLE;
SELECT ok(
  (SELECT is_current FROM public.fiscal_years WHERE year = (SELECT fiscal_year FROM late_year_test_clock))
  AND NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2098)
  AND NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2025)
  AND NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2100),
  'non_applicable_year_creation_does_not_switch: historical and future creation leave flags unchanged'
);
CREATE TEMP TABLE late_year_replay_audit_snapshot AS
SELECT id FROM public.audit_logs
WHERE table_name IN ('fiscal_years', 'budgets')
  AND (record_id = (SELECT fiscal_year::text FROM late_year_test_clock)
       OR record_id IN (SELECT id::text FROM public.budgets WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock)));
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"b6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok(
  $$SELECT public.create_fiscal_year_budgets(
    (SELECT fiscal_year FROM late_year_test_clock), '[]'::jsonb
  )$$,
  '23505', 'Fiscal year already exists',
  'fiscal_year_creation_replay_is_rejected_without_writes: duplicate applicable year is rejected');
RESET ROLE;
SELECT ok(
  (SELECT count(*) FROM public.fiscal_years WHERE year = (SELECT fiscal_year FROM late_year_test_clock)) = 1
  AND (SELECT count(*) FROM public.budgets WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock)) = 1
  AND (SELECT pg_catalog.count(*) FROM public.audit_logs
       WHERE table_name IN ('fiscal_years', 'budgets')
         AND (record_id = (SELECT fiscal_year::text FROM late_year_test_clock)
              OR record_id IN (SELECT id::text FROM public.budgets WHERE fiscal_year_id = (SELECT fiscal_year FROM late_year_test_clock))))
      = (SELECT pg_catalog.count(*) FROM late_year_replay_audit_snapshot),
  'fiscal_year_creation_replay_is_rejected_without_writes: year, budget, and audit counts are unchanged'
);

SELECT * FROM finish();
ROLLBACK;
