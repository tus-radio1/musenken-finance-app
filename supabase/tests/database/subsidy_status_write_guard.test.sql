-- pgTAP: PR2c closes direct Data API status writes without closing metadata
-- edits or the authenticated status RPC.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

INSERT INTO auth.users (id, email) VALUES
  ('d3000000-0000-4000-8000-000000000001', 'pr2c-applicant@example.test'),
  ('d3000000-0000-4000-8000-000000000002', 'pr2c-accounting@example.test'),
  ('d3000000-0000-4000-8000-000000000003', 'pr2c-admin@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('d3000000-0000-4000-8000-000000000001', 'PR2c Applicant', '993101', 1),
  ('d3000000-0000-4000-8000-000000000002', 'PR2c Accounting', '993102', 2),
  ('d3000000-0000-4000-8000-000000000003', 'PR2c Admin', '993103', 3);
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('d3300000-0000-4000-8000-000000000001', 'PR2c group', 'general');
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('d3100000-0000-4000-8000-000000000001', 'PR2c member', 'general', 'd3300000-0000-4000-8000-000000000001'),
  ('d3100000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('d3100000-0000-4000-8000-000000000003', 'PR2c admin', 'admin', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('d3000000-0000-4000-8000-000000000001', 'd3100000-0000-4000-8000-000000000001'),
  ('d3000000-0000-4000-8000-000000000002', 'd3100000-0000-4000-8000-000000000002'),
  ('d3000000-0000-4000-8000-000000000003', 'd3100000-0000-4000-8000-000000000003');
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, approved_amount, actual_amount,
  justification, status
) VALUES
  ('d3500000-0000-4000-8000-000000000001', 'activity', 1, 'equipment', 'd3300000-0000-4000-8000-000000000001', 'd3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'PR2c account target', 1000, NULL, 0, 'reason', 'pending'),
  ('d3500000-0000-4000-8000-000000000002', 'activity', 1, 'equipment', 'd3300000-0000-4000-8000-000000000001', 'd3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'PR2c admin target', 1000, NULL, 0, 'reason', 'pending'),
  ('d3500000-0000-4000-8000-000000000003', 'activity', 1, 'equipment', 'd3300000-0000-4000-8000-000000000001', 'd3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'PR2c applicant receipt', 1000, 800, 0, 'reason', 'approved'),
  ('d3500000-0000-4000-8000-000000000004', 'activity', 1, 'equipment', 'd3300000-0000-4000-8000-000000000001', 'd3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'PR2c soft-delete target', 1000, NULL, 0, 'reason', 'pending');

INSERT INTO public.financial_accounts (id, name, type)
VALUES ('d3700000-0000-4000-8000-000000000001', 'PR2c cash', 'cash');
INSERT INTO public.budgets (accounting_group_id, fiscal_year_id, amount)
SELECT 'd3300000-0000-4000-8000-000000000001', year, 5000
FROM public.fiscal_years WHERE is_current;
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  financial_account_id, transaction_kind, approval_status, created_by
)
SELECT
  'd3600000-0000-4000-8000-000000000001', start_date, -500,
  'PR2c group-year deletion target', 'd3300000-0000-4000-8000-000000000001', year,
  'd3700000-0000-4000-8000-000000000001', 'expense', 'approved',
  'd3000000-0000-4000-8000-000000000002'
FROM public.fiscal_years WHERE is_current;

SELECT ok(
  NOT (SELECT prosecdef FROM pg_catalog.pg_proc WHERE oid = 'private.guard_subsidy_items_status_write()'::regprocedure),
  'status-write guard is SECURITY INVOKER'
);
SELECT is(
  (SELECT tgname FROM pg_catalog.pg_trigger
   WHERE tgrelid = 'public.subsidy_items'::regclass
     AND NOT tgisinternal AND (tgtype & 2) = 2
   ORDER BY tgname LIMIT 1),
  'a_guard_subsidy_items_status_write',
  'status-write guard runs before existing row write guards'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"d3000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'accounting_received'
    WHERE id = 'd3500000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_status_rpc_required',
  '会計 cannot change status through a direct Data API update'
);
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET status = 'application_in_progress'
    WHERE id = 'd3500000-0000-4000-8000-000000000002'$$,
  '42501', 'subsidy_status_rpc_required',
  'admin cannot change status through a direct Data API update'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status
    ) VALUES (
      'activity', 1, 'equipment', 'd3300000-0000-4000-8000-000000000001',
      'd3000000-0000-4000-8000-000000000002',
      (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1),
      'PR2c direct nonpending insert', 1000, 'reason', 'approved'
    )$$,
  '42501', 'subsidy_status_rpc_required',
  'Data API insert must start in pending'
);
SELECT lives_ok(
  $$UPDATE public.subsidy_items
    SET status = 'pending', remarks = 'same status metadata edit'
    WHERE id = 'd3500000-0000-4000-8000-000000000001'$$,
  'resending an unchanged status with metadata remains allowed'
);
SELECT is(
  (SELECT remarks FROM public.subsidy_items WHERE id = 'd3500000-0000-4000-8000-000000000001'),
  'same status metadata edit',
  'same-status generic update persists metadata'
);
SELECT is(
  (public.set_subsidy_status(
    'd3500000-0000-4000-8000-000000000001', 'pending', 2,
    'accounting_received', NULL, NULL, false
  ) ->> 'applied'),
  'true', 'authenticated status RPC remains allowed'
);
SELECT is(
  public.soft_delete_subsidy_item('d3500000-0000-4000-8000-000000000004'),
  'd3500000-0000-4000-8000-000000000004'::uuid,
  'subsidy soft-delete RPC remains allowed after the status-write guard'
);
SELECT lives_ok(
  $$SELECT public.delete_group_year_data(
      'd3300000-0000-4000-8000-000000000001',
      (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1)
    )$$,
  'delete_group_year_data remains allowed after the status-write guard'
);
RESET ROLE;

SELECT ok(
  (SELECT deleted_at IS NOT NULL FROM public.subsidy_items
   WHERE id = 'd3500000-0000-4000-8000-000000000004'),
  'subsidy soft-delete timestamp is persisted'
);
SELECT is(
  (SELECT count(*) FROM public.transactions WHERE id = 'd3600000-0000-4000-8000-000000000001'),
  0::bigint, 'delete_group_year_data removes the matching transaction after the guard'
);
SELECT is(
  (SELECT count(*) FROM public.budgets
   WHERE accounting_group_id = 'd3300000-0000-4000-8000-000000000001'),
  0::bigint, 'delete_group_year_data removes the matching budget after the guard'
);

-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'd3000000-0000-4000-8000-000000000001/pr2c-receipt.png', NULL, '{"mimetype":"image/png","size":1}');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"d3000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT lives_ok(
  $$UPDATE public.subsidy_items
    SET receipt_url = 'd3000000-0000-4000-8000-000000000001/pr2c-receipt.png',
        remarks = 'applicant receipt edit'
    WHERE id = 'd3500000-0000-4000-8000-000000000003'$$,
  'applicant receipt and remarks edits remain allowed'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'd3500000-0000-4000-8000-000000000003'),
  2, 'applicant metadata edit still receives its version increment'
);
RESET ROLE;

SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claims', '{"role":"anon"}', true);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status
    ) VALUES (
      'activity', 1, 'equipment', 'd3300000-0000-4000-8000-000000000001',
      'd3000000-0000-4000-8000-000000000001',
      (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1),
      'PR2c anonymous direct nonpending insert', 1000, 'reason', 'approved'
    )$$,
  '42501', 'subsidy_status_rpc_required',
  'anon cannot insert a nonpending item through the Data API'
);
RESET ROLE;

SET LOCAL ROLE service_role;
SELECT lives_ok(
  $$UPDATE public.subsidy_items SET status = 'application_in_progress'
    WHERE id = 'd3500000-0000-4000-8000-000000000002'$$,
  'service_role maintenance remains outside the API status-write boundary'
);
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
