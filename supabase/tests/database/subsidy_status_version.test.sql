-- pgTAP: subsidy item version ownership, trigger order and audit rollback.
BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT no_plan();

INSERT INTO auth.users (id, email) VALUES
  ('b3000000-0000-4000-8000-000000000001', 'pr2-version-applicant@example.test'),
  ('b3000000-0000-4000-8000-000000000002', 'pr2-version-accounting@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('b3000000-0000-4000-8000-000000000001', 'PR2 version applicant', '993001', 1),
  ('b3000000-0000-4000-8000-000000000002', 'PR2 version accounting', '993002', 2);
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('b3300000-0000-4000-8000-000000000001', 'PR2 version group', 'general');
INSERT INTO public.roles (id, name, type)
VALUES ('b3100000-0000-4000-8000-000000000001', '会計', 'accounting');
INSERT INTO public.user_roles (user_id, role_id)
VALUES ('b3000000-0000-4000-8000-000000000002', 'b3100000-0000-4000-8000-000000000001');

SELECT col_type_is('public', 'subsidy_items', 'version', 'integer', 'version is an integer');
SELECT col_not_null('public', 'subsidy_items', 'version', 'version is not null');
SELECT col_default_is('public', 'subsidy_items', 'version', '1', 'version defaults to one');
SELECT ok(
  EXISTS (SELECT 1 FROM pg_catalog.pg_constraint
          WHERE conrelid = 'public.subsidy_items'::regclass
            AND conname = 'subsidy_items_version_positive' AND contype = 'c'),
  'version has a positive check constraint'
);
SELECT is(
  (SELECT t.tgname FROM pg_catalog.pg_trigger AS t
   WHERE t.tgrelid = 'public.subsidy_items'::regclass
     AND NOT t.tgisinternal AND (t.tgtype & 2) = 2
   ORDER BY t.tgname DESC LIMIT 1),
  'zz_subsidy_items_version',
  'version trigger is ordered after all row BEFORE write guards'
);
SELECT ok(
  NOT (SELECT p.prosecdef
       FROM pg_catalog.pg_proc AS p
       WHERE p.oid = 'private.guard_and_bump_subsidy_item_version()'::regprocedure),
  'version trigger function is SECURITY INVOKER'
);

INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id,
  fiscal_year_id, name, requested_amount, justification, status
) VALUES
  ('b3500000-0000-4000-8000-000000000001', 'activity', 1, 'equipment', 'b3300000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'Version row', 1000, 'reason', 'approved'),
  ('b3500000-0000-4000-8000-000000000002', 'activity', 1, 'equipment', 'b3300000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'Audit rollback row', 1000, 'reason', 'pending'),
  ('b3500000-0000-4000-8000-000000000003', 'activity', 1, 'equipment', 'b3300000-0000-4000-8000-000000000001', 'b3000000-0000-4000-8000-000000000001', (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1), 'Applicant receipt row', 1000, 'reason', 'approved');
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000001'),
  1, 'new item starts at version one'
);

UPDATE public.subsidy_items SET name = 'Version row edited'
WHERE id = 'b3500000-0000-4000-8000-000000000001';
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000001'),
  2, 'substantive metadata update increments once'
);
UPDATE public.subsidy_items SET updated_at = updated_at + interval '1 minute'
WHERE id = 'b3500000-0000-4000-8000-000000000001';
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000001'),
  2, 'updated_at-only change does not increment version'
);
UPDATE public.subsidy_items SET remarks = 'Metadata and status', status = 'accounting_received'
WHERE id = 'b3500000-0000-4000-8000-000000000001';
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000001'),
  3, 'multiple substantive fields in one update increment exactly once'
);

SET LOCAL ROLE service_role;
SELECT throws_ok(
  $$UPDATE public.subsidy_items SET version = 8
    WHERE id = 'b3500000-0000-4000-8000-000000000001'$$,
  '42501', 'subsidy_version_managed_by_database', 'writer cannot spoof an update version'
);
SELECT throws_ok(
  $$INSERT INTO public.subsidy_items (
      category, term, expense_type, accounting_group_id, applicant_id,
      fiscal_year_id, name, requested_amount, justification, status, version
    ) VALUES (
      'activity', 1, 'equipment', 'b3300000-0000-4000-8000-000000000001',
      'b3000000-0000-4000-8000-000000000001',
      (SELECT year FROM public.fiscal_years WHERE is_current LIMIT 1),
      'Spoof insert', 1000, 'reason', 'pending', 5
    )$$,
  '42501', 'subsidy_version_managed_by_database', 'writer cannot insert a nondefault version'
);
RESET ROLE;

-- #183: a JWT caller can attach a receipt path only when a real Storage object exists.
INSERT INTO storage.objects (bucket_id, name, owner, metadata) VALUES
  ('receipts', 'b3000000-0000-4000-8000-000000000001/receipt.png', NULL, '{"mimetype":"image/png","size":1}');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b3000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT lives_ok(
  $$UPDATE public.subsidy_items
    SET version = version, receipt_url = 'b3000000-0000-4000-8000-000000000001/receipt.png', remarks = 'Applicant receipt edit'
    WHERE id = 'b3500000-0000-4000-8000-000000000003'$$,
  'approved applicant receipt and remarks edit passes with unchanged version'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000003'),
  2, 'applicant receipt and remarks edit increments version once'
);
RESET ROLE;

UPDATE public.subsidy_items SET deleted_at = pg_catalog.now()
WHERE id = 'b3500000-0000-4000-8000-000000000001';
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000001'),
  4, 'soft delete increments version once'
);

CREATE FUNCTION public.pr2_fail_rpc_audit()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF NEW.source = 'db_rpc' AND NEW.record_id = 'b3500000-0000-4000-8000-000000000002' THEN
    RAISE EXCEPTION 'forced pr2 audit failure' USING ERRCODE = '23514';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER zz_pr2_fail_rpc_audit
BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION public.pr2_fail_rpc_audit();

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"b3000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT public.set_subsidy_status(
      'b3500000-0000-4000-8000-000000000002', 'pending', 1,
      'accounting_received', 'audit failure test', NULL, false
    )$$,
  '23514', 'forced pr2 audit failure', 'RPC audit failure aborts the complete mutation'
);
RESET ROLE;
SELECT is(
  (SELECT status::text FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000002'),
  'pending', 'audit failure rolls status back'
);
SELECT is(
  (SELECT version FROM public.subsidy_items WHERE id = 'b3500000-0000-4000-8000-000000000002'),
  1, 'audit failure rolls version back'
);

SELECT * FROM finish();
ROLLBACK;
