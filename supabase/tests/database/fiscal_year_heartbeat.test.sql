BEGIN;
CREATE EXTENSION IF NOT EXISTS pgtap WITH SCHEMA extensions;
SELECT plan(33);

-- Function attributes and grants.
SELECT is(
  (SELECT p.proconfig FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.run_fiscal_year_rollover()'::regprocedure),
  ARRAY['search_path=""']::text[],
  'run_fiscal_year_rollover has an empty search_path'
);
SELECT is(
  (SELECT pg_catalog.pg_get_userbyid(p.proowner) FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.run_fiscal_year_rollover()'::regprocedure),
  'postgres',
  'run_fiscal_year_rollover is owned by postgres'
);
SELECT ok(
  (SELECT NOT p.prosecdef FROM pg_catalog.pg_proc AS p
   WHERE p.oid = 'private.run_fiscal_year_rollover()'::regprocedure),
  'run_fiscal_year_rollover uses invoker security'
);
SELECT ok(
  NOT has_function_privilege('anon', 'private.run_fiscal_year_rollover()', 'EXECUTE')
  AND NOT has_function_privilege('authenticated', 'private.run_fiscal_year_rollover()', 'EXECUTE')
  AND NOT has_function_privilege('service_role', 'private.run_fiscal_year_rollover()', 'EXECUTE'),
  'API roles cannot execute run_fiscal_year_rollover'
);
SELECT ok(
  NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_proc AS p
    CROSS JOIN LATERAL pg_catalog.aclexplode(p.proacl) AS acl
    WHERE p.oid = 'private.run_fiscal_year_rollover()'::regprocedure
      AND acl.grantee = 0
  ),
  'run_fiscal_year_rollover is not executable by PUBLIC'
);

-- Cron job.
SELECT is(
  (SELECT pg_catalog.count(*) FROM cron.job
   WHERE jobname = 'update-fiscal-year' AND active),
  1::bigint,
  'exactly one active update-fiscal-year cron job exists'
);
SELECT is(
  (SELECT username FROM cron.job WHERE jobname = 'update-fiscal-year' AND active),
  'postgres',
  'update-fiscal-year cron job is owned by postgres'
);
SELECT is(
  (SELECT schedule FROM cron.job WHERE jobname = 'update-fiscal-year' AND active),
  '0 15 * * *',
  'update-fiscal-year still runs daily at 00:00 JST'
);
SELECT is(
  (SELECT command FROM cron.job WHERE jobname = 'update-fiscal-year' AND active),
  'SELECT private.run_fiscal_year_rollover();',
  'update-fiscal-year cron job calls the heartbeat wrapper'
);

-- API roles cannot call it.
SET LOCAL ROLE authenticated;
SELECT throws_ok(
  $$SELECT private.run_fiscal_year_rollover()$$,
  '42501', NULL,
  'authenticated cannot call run_fiscal_year_rollover'
);
RESET ROLE;
SET LOCAL ROLE anon;
SELECT throws_ok(
  $$SELECT private.run_fiscal_year_rollover()$$,
  '42501', NULL,
  'anon cannot call run_fiscal_year_rollover'
);
RESET ROLE;
SET LOCAL ROLE service_role;
SELECT throws_ok(
  $$SELECT private.run_fiscal_year_rollover()$$,
  '42501', NULL,
  'service_role cannot call run_fiscal_year_rollover'
);
RESET ROLE;

-- The identity guard rejects a postgres session that carries an API JWT.
SELECT pg_catalog.set_config('request.jwt.claims', '{"role":"authenticated"}', true);
SELECT throws_ok(
  $$SELECT private.run_fiscal_year_rollover()$$,
  '42501', 'Database scheduler identity required',
  'a request with an API role claim is rejected by the identity guard'
);
SELECT pg_catalog.set_config('request.jwt.claims', '{}', true);

-- Fixtures: all dates are relative to today's JST date so the test does not
-- rot when the seeded fiscal year stops covering today. Year 2240 is current
-- and covers today; the seeded year moves into the past.
CREATE TEMP TABLE heartbeat_clock AS
SELECT (pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date AS today;
CREATE TEMP TABLE heartbeat_queue_before AS
SELECT pg_catalog.count(*) AS n FROM net.http_request_queue;
UPDATE public.fiscal_years
SET start_date = (SELECT today - 400 FROM heartbeat_clock),
    end_date = (SELECT today - 300 FROM heartbeat_clock),
    is_current = false
WHERE year = 2026;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
SELECT 2240, today - 2, today + 5, true FROM heartbeat_clock;
DELETE FROM vault.secrets WHERE name = 'healthchecks_fiscal_year_ping_url';

-- No Vault secret: healthy result, no request queued, no error.
SELECT is(
  (SELECT pg_catalog.count(*) FROM vault.decrypted_secrets
   WHERE name = 'healthchecks_fiscal_year_ping_url'),
  0::bigint,
  'precondition: the ping URL secret is absent'
);
SELECT is(
  private.run_fiscal_year_rollover(), true,
  'without a secret a healthy state returns true'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue),
  (SELECT n FROM heartbeat_queue_before),
  'without a secret no request is queued'
);

-- With a Vault secret created inside this transaction (rolled back below).
SELECT vault.create_secret(
  'https://hc-ping.invalid/test',
  'healthchecks_fiscal_year_ping_url',
  'pgTAP test secret'
);

-- Healthy: exactly one current year covers today.
SELECT is(
  private.run_fiscal_year_rollover(), true,
  'healthy state returns true with a secret'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue)
    - (SELECT n FROM heartbeat_queue_before),
  1::bigint,
  'healthy state queues exactly one request'
);
SELECT is(
  (SELECT url FROM net.http_request_queue ORDER BY id DESC LIMIT 1),
  'https://hc-ping.invalid/test',
  'healthy state queues the success URL'
);
SELECT is(
  (SELECT method::text FROM net.http_request_queue ORDER BY id DESC LIMIT 1),
  'GET',
  'the heartbeat is a GET request'
);

-- Promotion: the current year ended yesterday and the next one starts today.
UPDATE heartbeat_queue_before SET n = (SELECT pg_catalog.count(*) FROM net.http_request_queue);
UPDATE public.fiscal_years
SET start_date = (SELECT today - 10 FROM heartbeat_clock),
    end_date = (SELECT today - 1 FROM heartbeat_clock)
WHERE year = 2240;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
SELECT 2241, today, today + 10, false FROM heartbeat_clock;
SELECT is(
  private.run_fiscal_year_rollover(), true,
  'promotion case returns true'
);
SELECT ok(
  (SELECT is_current FROM public.fiscal_years WHERE year = 2241)
  AND NOT (SELECT is_current FROM public.fiscal_years WHERE year = 2240),
  'the rollover promoted the year that covers today'
);
SELECT is(
  (SELECT url FROM net.http_request_queue ORDER BY id DESC LIMIT 1),
  'https://hc-ping.invalid/test',
  'promotion case queues the success URL'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue)
    - (SELECT n FROM heartbeat_queue_before),
  1::bigint,
  'promotion case queues exactly one request'
);

-- No year covers today: unhealthy, so the /fail URL is queued.
UPDATE heartbeat_queue_before SET n = (SELECT pg_catalog.count(*) FROM net.http_request_queue);
UPDATE public.fiscal_years
SET start_date = (SELECT today - 9 FROM heartbeat_clock),
    end_date = (SELECT today - 2 FROM heartbeat_clock)
WHERE year = 2241;
SELECT is(
  private.run_fiscal_year_rollover(), false,
  'no year covering today returns false'
);
SELECT is(
  (SELECT url FROM net.http_request_queue ORDER BY id DESC LIMIT 1),
  'https://hc-ping.invalid/test/fail',
  'no year covering today queues the /fail URL'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue)
    - (SELECT n FROM heartbeat_queue_before),
  1::bigint,
  'no year covering today queues exactly one request'
);

-- A rollover exception propagates and queues nothing.
UPDATE heartbeat_queue_before SET n = (SELECT pg_catalog.count(*) FROM net.http_request_queue);
UPDATE public.fiscal_years
SET start_date = (SELECT today - 1 FROM heartbeat_clock),
    end_date = (SELECT today + 1 FROM heartbeat_clock)
WHERE year = 2241;
INSERT INTO public.fiscal_years (year, start_date, end_date, is_current)
SELECT 2242, today, today + 10, NULL FROM heartbeat_clock;
SELECT throws_ok(
  $$SELECT private.run_fiscal_year_rollover()$$,
  '22023', NULL,
  'overlapping periods make the rollover exception propagate'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue),
  (SELECT n FROM heartbeat_queue_before),
  'an exception queues no request'
);

-- Unusable secret values are skipped silently (no request, no error).
DELETE FROM public.fiscal_years WHERE year = 2242;
UPDATE public.fiscal_years
SET start_date = (SELECT today - 1 FROM heartbeat_clock),
    end_date = (SELECT today + 1 FROM heartbeat_clock),
    is_current = true
WHERE year = 2241;
UPDATE public.fiscal_years SET is_current = false WHERE year = 2240;
UPDATE heartbeat_queue_before SET n = (SELECT pg_catalog.count(*) FROM net.http_request_queue);
SELECT vault.update_secret(
  (SELECT id FROM vault.secrets WHERE name = 'healthchecks_fiscal_year_ping_url'),
  'http://hc-ping.invalid/insecure'
);
SELECT is(
  private.run_fiscal_year_rollover(), true,
  'a non-https secret does not break the rollover'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue),
  (SELECT n FROM heartbeat_queue_before),
  'a non-https secret queues no request'
);
SELECT vault.update_secret(
  (SELECT id FROM vault.secrets WHERE name = 'healthchecks_fiscal_year_ping_url'),
  ''
);
SELECT is(
  private.run_fiscal_year_rollover(), true,
  'an empty secret does not break the rollover'
);
SELECT is(
  (SELECT pg_catalog.count(*) FROM net.http_request_queue),
  (SELECT n FROM heartbeat_queue_before),
  'an empty secret queues no request'
);

SELECT * FROM finish();
ROLLBACK;
