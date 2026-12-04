BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;

INSERT INTO auth.users (
  id, email, encrypted_password, raw_app_meta_data, raw_user_meta_data
) VALUES
  ('c6100000-0000-4000-8000-000000000001', 'password-admin@example.test', 'admin-hash', '{}'::jsonb, '{}'::jsonb),
  ('c6100000-0000-4000-8000-000000000002', 'password-accounting@example.test', 'accounting-hash', '{}'::jsonb, '{}'::jsonb),
  ('c6100000-0000-4000-8000-000000000003', 'password-chair@example.test', 'chair-hash', '{}'::jsonb, '{}'::jsonb),
  ('c6100000-0000-4000-8000-000000000004', 'password-vice@example.test', 'vice-hash', '{}'::jsonb, '{}'::jsonb),
  ('c6100000-0000-4000-8000-000000000005', 'password-target@example.test', 'target-hash',
    '{"target_secret":"app-metadata-secret"}'::jsonb,
    '{"target_secret":"user-metadata-secret"}'::jsonb),
  ('c6100000-0000-4000-8000-000000000006', 'password-member@example.test', 'member-hash', '{}'::jsonb, '{}'::jsonb);
INSERT INTO public.profiles (id, name, student_number, grade) VALUES
  ('c6100000-0000-4000-8000-000000000001', 'Password admin', '9900001', 2),
  ('c6100000-0000-4000-8000-000000000002', 'Password accounting', '9900002', 2),
  ('c6100000-0000-4000-8000-000000000003', 'Password chair', '9900003', 2),
  ('c6100000-0000-4000-8000-000000000004', 'Password vice', '9900004', 2),
  ('c6100000-0000-4000-8000-000000000005', 'Password target', '9900005', 2),
  ('c6100000-0000-4000-8000-000000000006', 'Password member', '9900006', 2);
INSERT INTO public.roles (id, name, type, accounting_group_id) VALUES
  ('c6110000-0000-4000-8000-000000000001', 'Password audit admin', 'admin', NULL),
  ('c6110000-0000-4000-8000-000000000002', '会計', 'accounting', NULL),
  ('c6110000-0000-4000-8000-000000000003', '部長', 'general', NULL),
  ('c6110000-0000-4000-8000-000000000004', '副部長', 'general', NULL),
  ('c6110000-0000-4000-8000-000000000005', 'Password audit member', 'general', NULL);
INSERT INTO public.user_roles (user_id, role_id) VALUES
  ('c6100000-0000-4000-8000-000000000001', 'c6110000-0000-4000-8000-000000000001'),
  ('c6100000-0000-4000-8000-000000000002', 'c6110000-0000-4000-8000-000000000002'),
  ('c6100000-0000-4000-8000-000000000003', 'c6110000-0000-4000-8000-000000000003'),
  ('c6100000-0000-4000-8000-000000000004', 'c6110000-0000-4000-8000-000000000004'),
  ('c6100000-0000-4000-8000-000000000006', 'c6110000-0000-4000-8000-000000000005');

SELECT plan(27);

SELECT ok(has_function_privilege('authenticated', 'public.audit_member_password_reset_request(uuid)', 'EXECUTE'),
  'authenticated can call the password reset request audit RPC');
SELECT ok(
  NOT has_function_privilege('anon', 'public.audit_member_password_reset_request(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'public.audit_member_password_reset_request(uuid)', 'EXECUTE'),
  'anon and service_role cannot execute the password reset audit RPC'
);
SELECT ok(
  (SELECT pg_catalog.pg_get_userbyid(p.proowner) = 'postgres' AND p.prosecdef
          AND p.proconfig = ARRAY['search_path=""']::text[]
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.audit_member_password_reset_request(uuid)'::regprocedure),
  'password reset audit RPC is postgres-owned SECURITY DEFINER with an empty search_path'
);
SELECT ok(
  (SELECT p.pronargs = 1 AND p.proargnames = ARRAY['p_user_id']::text[]
   FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'public.audit_member_password_reset_request(uuid)'::regprocedure),
  'password_reset_audit_rpc_accepts_only_the_target_user_id'
);

CREATE TEMP TABLE target_auth_snapshot AS
SELECT id, encrypted_password, raw_app_meta_data, raw_user_meta_data
FROM auth.users WHERE id = 'c6100000-0000-4000-8000-000000000005';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000001"}', true);
SELECT is(
  public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005') IS NOT NULL,
  true,
  'admin writes a password reset request event'
);
RESET ROLE;
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs
   WHERE table_name = 'profiles' AND record_id = 'c6100000-0000-4000-8000-000000000005'
     AND action = 'UPDATE' AND new_data ->> 'event' = 'password_reset_requested'),
  1::bigint,
  'one request event was inserted for the authorized call'
);
SELECT ok(
  (SELECT old_data IS NULL
          AND new_data = pg_catalog.jsonb_build_object(
            'event', 'password_reset_requested',
            'target_user_id', 'c6100000-0000-4000-8000-000000000005'
          )
          AND changed_by = 'c6100000-0000-4000-8000-000000000001'::uuid
          AND source = 'db_rpc' AND actor_kind = 'user'
          AND actor_label IS NULL AND operation_id IS NULL
          AND id IS NOT NULL AND changed_at IS NOT NULL
   FROM public.audit_logs
   WHERE table_name = 'profiles' AND record_id = 'c6100000-0000-4000-8000-000000000005'
     AND action = 'UPDATE' AND new_data ->> 'event' = 'password_reset_requested'),
  'request event matches every fixed audit field and default'
);
SELECT ok(
  (SELECT new_data - ARRAY['event', 'target_user_id'] = '{}'::jsonb
          AND new_data ?& ARRAY['event', 'target_user_id']
          AND NOT (new_data::text LIKE '%secret%')
   FROM public.audit_logs
   WHERE table_name = 'profiles' AND record_id = 'c6100000-0000-4000-8000-000000000005'
     AND action = 'UPDATE' AND new_data ->> 'event' = 'password_reset_requested'),
  'request snapshot contains only its event marker and target ID'
);
SELECT ok(
  (SELECT u.encrypted_password = before.encrypted_password
          AND u.raw_app_meta_data = before.raw_app_meta_data
          AND u.raw_user_meta_data = before.raw_user_meta_data
   FROM auth.users AS u CROSS JOIN target_auth_snapshot AS before
   WHERE u.id = before.id),
  'the RPC leaves target Auth credentials and metadata unchanged'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000002"}', true);
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005')$$,
  '42501', 'Admin permission required', 'accounting cannot request another member password reset');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000003"}', true);
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005')$$,
  '42501', 'Admin permission required', 'chair cannot request another member password reset');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000004"}', true);
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005')$$,
  '42501', 'Admin permission required', 'vice chair cannot request another member password reset');
RESET ROLE;

UPDATE auth.users SET raw_app_meta_data = '{"must_change_password":true}'::jsonb
WHERE id = 'c6100000-0000-4000-8000-000000000001';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000001","app_metadata":{"must_change_password":true}}', true);
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005')$$,
  '42501', 'Password change required', 'pending-password admin is denied before writing the request event');
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000001')$$,
  '42501', 'Password change required', 'pending-password admin is still gated before self-target validation');
RESET ROLE;
UPDATE auth.users SET raw_app_meta_data = '{}'::jsonb
WHERE id = 'c6100000-0000-4000-8000-000000000001';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000001')$$,
  '42501', 'Cannot request a password reset for yourself', 'admin cannot target their own account');
SELECT throws_ok($$SELECT public.audit_member_password_reset_request(NULL)$$,
  '22023', 'Target user is required', 'null target is rejected');
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000099')$$,
  'P0002', 'Target user does not exist', 'missing Auth target is rejected');
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005', 'forged')$$,
  '42883', NULL, 'authenticated callers cannot supply forged actor or event fields');
SELECT ok(
  NOT pg_catalog.has_table_privilege('authenticated', 'public.audit_logs', 'INSERT'),
  'authenticated callers have no direct audit table insertion privilege'
);
SELECT throws_ok($$INSERT INTO public.audit_logs (table_name, record_id, action, changed_by, source, actor_kind)
  VALUES ('profiles', 'c6100000-0000-4000-8000-000000000005', 'UPDATE',
          'c6100000-0000-4000-8000-000000000001', 'db_rpc', 'user')$$,
  '42501', NULL, 'direct audit table insertion remains denied');
RESET ROLE;

CREATE FUNCTION pg_temp.reject_password_request_audit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
  IF NEW.new_data ->> 'event' = 'password_reset_requested' THEN
    RAISE EXCEPTION 'forced password audit failure';
  END IF;
  RETURN NEW;
END;
$$;
CREATE TRIGGER reject_password_request_audit BEFORE INSERT ON public.audit_logs
FOR EACH ROW EXECUTE FUNCTION pg_temp.reject_password_request_audit();
CREATE TEMP TABLE password_audit_failure_snapshot AS
SELECT id FROM public.audit_logs WHERE table_name = 'profiles'
  AND record_id = 'c6100000-0000-4000-8000-000000000005';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000001"}', true);
SELECT throws_ok($$SELECT public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005')$$,
  'P0001', 'forced password audit failure', 'injected audit insertion failure propagates to the caller');
RESET ROLE;
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs WHERE table_name = 'profiles'
   AND record_id = 'c6100000-0000-4000-8000-000000000005'),
  (SELECT pg_catalog.count(*) FROM password_audit_failure_snapshot),
  'failed request insertion creates no audit row'
);
DROP TRIGGER reject_password_request_audit ON public.audit_logs;

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000001"}', true);
SELECT is(
  public.audit_member_password_reset_request('c6100000-0000-4000-8000-000000000005') IS NOT NULL,
  true,
  'a second authorized request is independently recorded'
);
RESET ROLE;
SELECT is(
  (SELECT pg_catalog.count(*) FROM public.audit_logs WHERE table_name = 'profiles'
   AND record_id = 'c6100000-0000-4000-8000-000000000005'
   AND new_data ->> 'event' = 'password_reset_requested'),
  2::bigint,
  'each separately authorized request adds one event'
);

SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000001"}', true);
SELECT is((SELECT pg_catalog.count(*) FROM public.audit_logs
  WHERE table_name = 'profiles' AND record_id = 'c6100000-0000-4000-8000-000000000005'
    AND new_data ->> 'event' = 'password_reset_requested'),
  2::bigint, 'admin can read the request events');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000002"}', true);
SELECT is((SELECT pg_catalog.count(*) FROM public.audit_logs
  WHERE table_name = 'profiles' AND record_id = 'c6100000-0000-4000-8000-000000000005'
    AND new_data ->> 'event' = 'password_reset_requested'),
  2::bigint, 'accounting can read the request events');
SELECT set_config('request.jwt.claims', '{"role":"authenticated","sub":"c6100000-0000-4000-8000-000000000006"}', true);
SELECT is((SELECT pg_catalog.count(*) FROM public.audit_logs
  WHERE table_name = 'profiles' AND record_id = 'c6100000-0000-4000-8000-000000000005'
    AND new_data ->> 'event' = 'password_reset_requested'),
  0::bigint, 'other viewers cannot read the request events');
RESET ROLE;

SELECT * FROM finish();
ROLLBACK;
