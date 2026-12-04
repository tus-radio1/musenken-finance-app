BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

INSERT INTO auth.users (id, email) VALUES
  ('e9010000-0000-4000-8000-000000000001', 'audit-member@example.test'),
  ('e9010000-0000-4000-8000-000000000002', 'audit-admin@example.test'),
  ('e9010000-0000-4000-8000-000000000003', 'audit-accounting@example.test'),
  ('e9010000-0000-4000-8000-000000000004', 'audit-other@example.test'),
  ('e9010000-0000-4000-8000-000000000005', 'audit-profile-redaction@example.test');
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('e9010000-0000-4000-8000-000000000001', 'Audit member', '8800001', 1),
  ('e9010000-0000-4000-8000-000000000002', 'Audit admin', '8800002', 2),
  ('e9010000-0000-4000-8000-000000000003', 'Audit accounting', '8800003', 3),
  ('e9010000-0000-4000-8000-000000000004', 'Audit other', '8800004', 4);
INSERT INTO public.roles (id, name, type) VALUES
  ('e9020000-0000-4000-8000-000000000001', 'Audit member', 'general'),
  ('e9020000-0000-4000-8000-000000000002', 'Audit admin', 'admin'),
  ('e9020000-0000-4000-8000-000000000003', '会計', 'accounting'),
  ('e9020000-0000-4000-8000-000000000004', 'Audit alternate', 'general'),
  ('e9020000-0000-4000-8000-000000000005', 'Audit third', 'general');
INSERT INTO public.user_roles (id, user_id, role_id) VALUES
  ('e9030000-0000-4000-8000-000000000001', 'e9010000-0000-4000-8000-000000000001', 'e9020000-0000-4000-8000-000000000001'),
  ('e9030000-0000-4000-8000-000000000002', 'e9010000-0000-4000-8000-000000000002', 'e9020000-0000-4000-8000-000000000002'),
  ('e9030000-0000-4000-8000-000000000003', 'e9010000-0000-4000-8000-000000000003', 'e9020000-0000-4000-8000-000000000003');
INSERT INTO public.accounting_groups (id, name, type)
VALUES ('e9040000-0000-4000-8000-000000000001', 'Audit integrity group', 'general');
INSERT INTO public.fiscal_years (year, start_date, end_date) VALUES
  (2097, DATE '2097-04-01', DATE '2098-03-31'),
  (2098, DATE '2098-04-01', DATE '2099-03-31');
INSERT INTO public.financial_accounts (id, name, type)
VALUES ('e9050000-0000-4000-8000-000000000001', 'Audit integrity cash', 'cash');
INSERT INTO public.audit_logs (id, table_name, record_id, action, changed_by)
VALUES ('e9130000-0000-4000-8000-000000000001', 'profiles', 'e9010000-0000-4000-8000-000000000001', 'UPDATE', 'e9010000-0000-4000-8000-000000000001');

INSERT INTO public.budgets (id, accounting_group_id, fiscal_year_id, amount) VALUES
  ('e9060000-0000-4000-8000-000000000001', 'e9040000-0000-4000-8000-000000000001', 2097, 100),
  ('e9060000-0000-4000-8000-000000000002', 'e9040000-0000-4000-8000-000000000001', 2098, 200);
INSERT INTO public.budgets (id, accounting_group_id, fiscal_year_id, amount)
VALUES ('e9060000-0000-4000-8000-000000000099', 'e9040000-0000-4000-8000-000000000001', 2097, 150)
ON CONFLICT (accounting_group_id, fiscal_year_id) DO UPDATE SET amount = EXCLUDED.amount;

INSERT INTO public.user_roles (id, user_id, role_id) VALUES
  ('e9030000-0000-4000-8000-000000000004', 'e9010000-0000-4000-8000-000000000004', 'e9020000-0000-4000-8000-000000000001'),
  ('e9030000-0000-4000-8000-000000000005', 'e9010000-0000-4000-8000-000000000004', 'e9020000-0000-4000-8000-000000000004');
UPDATE public.user_roles SET role_id = 'e9020000-0000-4000-8000-000000000005'
WHERE id = 'e9030000-0000-4000-8000-000000000004';
DELETE FROM public.user_roles WHERE id = 'e9030000-0000-4000-8000-000000000005';

INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, financial_account_id, transaction_kind, receipt_url
) VALUES
  ('e9110000-0000-4000-8000-000000000001', DATE '2097-05-01', -100, 'Member pending', 'e9040000-0000-4000-8000-000000000001', 2097, 'e9010000-0000-4000-8000-000000000001', 'e9050000-0000-4000-8000-000000000001', 'expense', 'e9010000-0000-4000-8000-000000000001/member-receipt.pdf'),
  ('e9110000-0000-4000-8000-000000000002', DATE '2097-05-02', -200, 'Admin self row', 'e9040000-0000-4000-8000-000000000001', 2097, 'e9010000-0000-4000-8000-000000000002', 'e9050000-0000-4000-8000-000000000001', 'expense', NULL),
  ('e9110000-0000-4000-8000-000000000003', DATE '2097-05-03', -300, 'Other row', 'e9040000-0000-4000-8000-000000000001', 2097, 'e9010000-0000-4000-8000-000000000001', 'e9050000-0000-4000-8000-000000000001', 'expense', NULL),
  ('e9110000-0000-4000-8000-000000000004', DATE '2097-05-04', -400, 'Multirow one', 'e9040000-0000-4000-8000-000000000001', 2097, 'e9010000-0000-4000-8000-000000000004', 'e9050000-0000-4000-8000-000000000001', 'expense', NULL),
  ('e9110000-0000-4000-8000-000000000005', DATE '2097-05-05', -500, 'Multirow two', 'e9040000-0000-4000-8000-000000000001', 2097, 'e9010000-0000-4000-8000-000000000004', 'e9050000-0000-4000-8000-000000000001', 'expense', NULL),
  ('e9110000-0000-4000-8000-000000000006', DATE '2097-05-06', -600, 'Audit rejection row', 'e9040000-0000-4000-8000-000000000001', 2097, 'e9010000-0000-4000-8000-000000000001', 'e9050000-0000-4000-8000-000000000001', 'expense', NULL);
INSERT INTO public.subsidy_items (
  id, category, term, expense_type, accounting_group_id, applicant_id, fiscal_year_id,
  name, requested_amount, justification, evidence_url
) VALUES (
  'e9120000-0000-4000-8000-000000000001', 'activity', 1, 'other',
  'e9040000-0000-4000-8000-000000000001', 'e9010000-0000-4000-8000-000000000001', 2097,
  'Audit subsidy', 100, 'Integrity fixture', 'e9010000-0000-4000-8000-000000000001/evidence.pdf'
);

SELECT plan(47);

SELECT ok(NOT has_table_privilege('anon', 'public.audit_logs', 'INSERT'), 'anon has no audit INSERT privilege');
SELECT ok(NOT has_table_privilege('anon', 'public.audit_logs', 'UPDATE'), 'anon has no audit UPDATE privilege');
SELECT ok(NOT has_table_privilege('anon', 'public.audit_logs', 'DELETE'), 'anon has no audit DELETE privilege');
SELECT ok(NOT has_table_privilege('anon', 'public.audit_logs', 'TRUNCATE'), 'anon has no audit TRUNCATE privilege');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.audit_logs (table_name, record_id, action, changed_by, source, actor_kind) VALUES ('profiles', 'e9010000-0000-4000-8000-000000000001', 'UPDATE', 'e9010000-0000-4000-8000-000000000002', 'db_rpc', 'system')$$, '42501', NULL, 'member cannot forge audit actor or source');
SELECT throws_ok($$UPDATE public.audit_logs SET new_data = '{}' WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'member cannot update audit rows');
SELECT throws_ok($$DELETE FROM public.audit_logs WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'member cannot delete audit rows');
SELECT throws_ok($$TRUNCATE public.audit_logs$$, '42501', NULL, 'member cannot truncate audit rows');

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.audit_logs (table_name, record_id, action, changed_by, source, actor_kind) VALUES ('profiles', 'e9010000-0000-4000-8000-000000000001', 'UPDATE', 'e9010000-0000-4000-8000-000000000001', 'db_rpc', 'user')$$, '42501', NULL, 'admin cannot forge audit actor or source');
SELECT throws_ok($$UPDATE public.audit_logs SET new_data = '{}' WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'admin cannot update audit rows');
SELECT throws_ok($$DELETE FROM public.audit_logs WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'admin cannot delete audit rows');
SELECT throws_ok($$TRUNCATE public.audit_logs$$, '42501', NULL, 'admin cannot truncate audit rows');

RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000003","role":"authenticated"}', true);
SELECT throws_ok($$INSERT INTO public.audit_logs (table_name, record_id, action, changed_by, source, actor_kind) VALUES ('profiles', 'e9010000-0000-4000-8000-000000000001', 'UPDATE', 'e9010000-0000-4000-8000-000000000001', 'legacy', 'service')$$, '42501', NULL, 'accounting cannot forge audit actor or source');
SELECT throws_ok($$UPDATE public.audit_logs SET new_data = '{}' WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'accounting cannot update audit rows');
SELECT throws_ok($$DELETE FROM public.audit_logs WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'accounting cannot delete audit rows');
SELECT throws_ok($$TRUNCATE public.audit_logs$$, '42501', NULL, 'accounting cannot truncate audit rows');

RESET ROLE;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000002","role":"service_role"}', true);
SELECT throws_ok($$INSERT INTO public.audit_logs (table_name, record_id, action, changed_by, source, actor_kind) VALUES ('profiles', 'e9010000-0000-4000-8000-000000000002', 'UPDATE', 'e9010000-0000-4000-8000-000000000002', 'db_trigger', 'user')$$, '42501', NULL, 'service_role cannot forge audit actor or source');
SELECT throws_ok($$UPDATE public.audit_logs SET new_data = '{}' WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'service_role cannot update audit rows');
SELECT throws_ok($$DELETE FROM public.audit_logs WHERE id = 'e9130000-0000-4000-8000-000000000001'$$, '42501', NULL, 'service_role cannot delete audit rows');
SELECT throws_ok($$TRUNCATE public.audit_logs$$, '42501', NULL, 'service_role cannot truncate audit rows');

RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);
INSERT INTO public.profiles (id, name, student_number, grade)
VALUES ('e9010000-0000-4000-8000-000000000005', 'Profile redaction', '8800005', 2);
UPDATE public.profiles SET student_number = '8800995'
WHERE id = 'e9010000-0000-4000-8000-000000000005';
UPDATE public.profiles SET name = name
WHERE id = 'e9010000-0000-4000-8000-000000000005';
UPDATE public.profiles SET updated_at = updated_at + interval '1 second'
WHERE id = 'e9010000-0000-4000-8000-000000000005';

SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'e9010000-0000-4000-8000-000000000005' AND action = 'UPDATE'), 1::bigint, 'profile no-op and updated_at-only writes do not create events');
SELECT ok((SELECT NOT (old_data ? 'student_number') AND NOT (new_data ? 'student_number') AND old_data -> 'changed_columns' = '["student_number"]'::jsonb AND new_data -> 'changed_columns' = '["student_number"]'::jsonb FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'e9010000-0000-4000-8000-000000000005' AND action = 'UPDATE'), 'student-number-only change records the field name without its value');
SELECT ok((SELECT NOT (new_data ? 'student_number') AND new_data -> 'changed_columns' ? 'student_number' FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'e9010000-0000-4000-8000-000000000005' AND action = 'INSERT'), 'profile insert redacts the student number value');
DELETE FROM public.profiles WHERE id = 'e9010000-0000-4000-8000-000000000005';
SELECT ok((SELECT NOT (old_data ? 'student_number') AND old_data -> 'changed_columns' ? 'student_number' FROM public.audit_logs WHERE table_name = 'profiles' AND record_id = 'e9010000-0000-4000-8000-000000000005' AND action = 'DELETE'), 'profile delete redacts the student number value');

SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000001' AND action = 'INSERT' AND new_data ->> 'receipt_url' = 'e9010000-0000-4000-8000-000000000001/member-receipt.pdf'), 1::bigint, 'transaction insert uses its UUID key and preserves receipt evidence');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'user_roles' AND record_id IN ('e9030000-0000-4000-8000-000000000004', 'e9030000-0000-4000-8000-000000000005') AND action IN ('INSERT', 'UPDATE', 'DELETE')), 4::bigint, 'user_roles multirow insert, update, and delete use their UUID keys');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'budgets' AND record_id = 'e9060000-0000-4000-8000-000000000001' AND action = 'UPDATE' AND new_data ->> 'amount' = '150'), 1::bigint, 'budget upsert records the updated UUID primary key');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'subsidy_items' AND record_id = 'e9120000-0000-4000-8000-000000000001' AND action = 'INSERT' AND new_data ->> 'evidence_url' = 'e9010000-0000-4000-8000-000000000001/evidence.pdf'), 1::bigint, 'subsidy insert preserves evidence with its UUID key');

UPDATE public.budgets SET amount = amount WHERE id = 'e9060000-0000-4000-8000-000000000002';
UPDATE public.budgets SET amount = amount + 1 WHERE id = 'e9060000-0000-4000-8000-000000000002';
DELETE FROM public.budgets WHERE id = 'e9060000-0000-4000-8000-000000000002';
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'budgets' AND record_id = 'e9060000-0000-4000-8000-000000000002' AND action IN ('INSERT', 'UPDATE', 'DELETE')), 3::bigint, 'budget insert, update, and delete each create one event');

UPDATE public.subsidy_items SET remarks = 'Updated evidence' WHERE id = 'e9120000-0000-4000-8000-000000000001';
DELETE FROM public.subsidy_items WHERE id = 'e9120000-0000-4000-8000-000000000001';
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'subsidy_items' AND record_id = 'e9120000-0000-4000-8000-000000000001' AND action IN ('INSERT', 'UPDATE', 'DELETE') AND old_data ->> 'evidence_url' = 'e9010000-0000-4000-8000-000000000001/evidence.pdf'), 2::bigint, 'subsidy update and delete preserve the old evidence URL');

UPDATE public.transactions SET description = 'Multirow updated'
WHERE id IN ('e9110000-0000-4000-8000-000000000004', 'e9110000-0000-4000-8000-000000000005');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id IN ('e9110000-0000-4000-8000-000000000004', 'e9110000-0000-4000-8000-000000000005') AND action = 'UPDATE' AND new_data ->> 'description' = 'Multirow updated'), 2::bigint, 'multirow transaction update creates one event per row');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000001","role":"authenticated"}', true);
UPDATE public.transactions SET description = 'Applicant update'
WHERE id = 'e9110000-0000-4000-8000-000000000001';
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000001' AND action = 'UPDATE' AND source = 'db_trigger' AND actor_kind = 'user' AND changed_by = 'e9010000-0000-4000-8000-000000000001' AND old_data ->> 'description' = 'Member pending' AND new_data ->> 'description' = 'Applicant update'), 1::bigint, 'direct applicant update records actual old and new rows with JWT actor');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE record_id = 'e9110000-0000-4000-8000-000000000001' AND action = 'UPDATE'), 1::bigint, 'applicant can read their own audit event');
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'approved' WHERE id = 'e9110000-0000-4000-8000-000000000001'$$, '42501', NULL, 'non-admin self-approval remains denied');

RESET ROLE;
SET LOCAL ROLE service_role;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000002","role":"service_role"}', true);
UPDATE public.transactions SET remarks = 'service write'
WHERE id = 'e9110000-0000-4000-8000-000000000005';
SELECT set_config('request.jwt.claims', '{"role":"service_role"}', true);
INSERT INTO public.transactions (
  id, date, amount, description, accounting_group_id, fiscal_year_id,
  created_by, financial_account_id, transaction_kind
) VALUES (
  'e9110000-0000-4000-8000-000000000007', DATE '2097-05-07', -700,
  'Service JWT without subject', 'e9040000-0000-4000-8000-000000000001', 2097,
  'e9010000-0000-4000-8000-000000000001', 'e9050000-0000-4000-8000-000000000001', 'expense'
);
RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);
UPDATE public.transactions SET remarks = 'postgres write'
WHERE id = 'e9110000-0000-4000-8000-000000000004';
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000005' AND action = 'UPDATE' AND source = 'db_trigger' AND actor_kind = 'service' AND changed_by IS NULL), 1::bigint, 'service JWT with subject is classified as service without an actor');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000007' AND action = 'INSERT' AND source = 'db_trigger' AND actor_kind = 'service' AND changed_by IS NULL), 1::bigint, 'service JWT without subject is classified as service without an actor');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000004' AND action = 'UPDATE' AND source = 'db_trigger' AND actor_kind = 'unknown' AND changed_by IS NULL AND new_data ->> 'remarks' = 'postgres write'), 1::bigint, 'postgres write without JWT is classified as unknown');

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000002","role":"authenticated"}', true);
UPDATE public.transactions
SET approval_status = 'approved', approved_by = 'e9010000-0000-4000-8000-000000000002', approved_at = pg_catalog.now()
WHERE id = 'e9110000-0000-4000-8000-000000000002';
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000002' AND action = 'UPDATE' AND new_data ->> 'break_glass' = 'admin_self_row_correction'), 1::bigint, 'admin self-row approval correction gets one derived marker');
UPDATE public.transactions SET description = 'Admin content correction'
WHERE id = 'e9110000-0000-4000-8000-000000000002';
SELECT ok((SELECT NOT (new_data ? 'break_glass') FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000002' AND action = 'UPDATE' AND new_data ->> 'description' = 'Admin content correction'), 'admin content-only change has no break-glass marker');
UPDATE public.transactions SET approval_status = 'approved', approved_by = 'e9010000-0000-4000-8000-000000000002', approved_at = pg_catalog.now()
WHERE id = 'e9110000-0000-4000-8000-000000000003';
SELECT ok((SELECT NOT (new_data ? 'break_glass') FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000003' AND action = 'UPDATE'), 'admin correction of another row has no break-glass marker');

RESET ROLE;
CREATE FUNCTION pg_temp.reject_selected_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.record_id IN ('e9110000-0000-4000-8000-000000000001', 'e9110000-0000-4000-8000-000000000006') THEN
    RAISE EXCEPTION 'test audit rejection';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_selected_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_selected_audit();
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000001","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET remarks = 'must roll back' WHERE id = 'e9110000-0000-4000-8000-000000000001'$$, 'P0001', 'test audit rejection', 'audit failure aborts an ordinary update');
SELECT ok((SELECT remarks IS NULL FROM public.transactions WHERE id = 'e9110000-0000-4000-8000-000000000001'), 'ordinary update rolls back on audit failure');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000001' AND action = 'UPDATE'), 1::bigint, 'failed ordinary update leaves no residual event');
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"sub":"e9010000-0000-4000-8000-000000000002","role":"authenticated"}', true);
SELECT throws_ok($$UPDATE public.transactions SET approval_status = 'approved', approved_by = 'e9010000-0000-4000-8000-000000000002', approved_at = pg_catalog.now() WHERE id = 'e9110000-0000-4000-8000-000000000006'$$, 'P0001', 'test audit rejection', 'failed admin correction aborts');
SELECT ok((SELECT approval_status = 'pending' FROM public.transactions WHERE id = 'e9110000-0000-4000-8000-000000000006'), 'failed admin correction leaves the row unchanged');
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000006' AND action = 'UPDATE'), 0::bigint, 'failed admin correction leaves no event');

RESET ROLE;
SELECT set_config('request.jwt.claims', '{}', true);
DROP TRIGGER reject_selected_audit ON public.audit_logs;
DELETE FROM public.transactions WHERE id = 'e9110000-0000-4000-8000-000000000001';
SELECT is((SELECT count(*) FROM public.audit_logs WHERE table_name = 'transactions' AND record_id = 'e9110000-0000-4000-8000-000000000001' AND action = 'DELETE' AND old_data ->> 'receipt_url' = 'e9010000-0000-4000-8000-000000000001/member-receipt.pdf'), 1::bigint, 'transaction delete preserves its receipt URL in the old snapshot');

SELECT * FROM finish();
ROLLBACK;
