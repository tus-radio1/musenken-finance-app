-- =============================================================================
-- Fiscal-year rollover heartbeat (Issue #75, PR4)
-- =============================================================================
-- The daily `update-fiscal-year` cron job now calls
-- private.run_fiscal_year_rollover(), which runs the existing rollover and then
-- sends a Healthchecks.io heartbeat through pg_net.
--
-- Vault secret (value is NEVER stored in Git):
--   name: healthchecks_fiscal_year_ping_url
--   Inserted manually, on production only, after this migration is deployed:
--     select vault.create_secret(
--       '<healthchecks ping URL>',
--       'healthchecks_fiscal_year_ping_url',
--       'Healthchecks ping URL for the update-fiscal-year cron job'
--     );
--   See docs/manual/operations/monitoring.md.
--   Without the secret (local, CI, staging) the rollover still runs, a NOTICE
--   without any URL is raised, and no request is sent.
--
-- Health is judged from the resulting state, not from the boolean returned by
-- private.rollover_fiscal_year(): the job runs every day, so that function
-- returns false on every normal day. Healthy means exactly one fiscal year is
-- current and covers today's JST date; anything else sends the `/fail` URL.
--
-- Failure semantics:
--   * An exception from private.rollover_fiscal_year() is NOT caught. The cron
--     transaction rolls back, pg_net sends nothing (it sends only after
--     commit), and Healthchecks alerts once the grace period passes.
--   * The single EXCEPTION block below wraps only the enqueue of the heartbeat.
--     It is a deliberate, documented exception to "do not swallow errors": a
--     fault in monitoring must not roll back a correct rollover, and the
--     missing ping is itself detected by Healthchecks. It reports the SQLSTATE
--     only, so neither the URL nor the secret can leak into logs.
-- =============================================================================
BEGIN;
CREATE EXTENSION IF NOT EXISTS pg_cron SCHEMA pg_catalog;
CREATE EXTENSION IF NOT EXISTS pg_net SCHEMA extensions;

CREATE OR REPLACE FUNCTION private.run_fiscal_year_rollover()
RETURNS boolean
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $function$
DECLARE
  v_today date;
  v_healthy boolean;
  v_url text;
BEGIN
  IF current_user <> 'postgres' OR session_user <> 'postgres'
     OR auth.role() IS NOT NULL OR auth.uid() IS NOT NULL THEN
    RAISE EXCEPTION 'Database scheduler identity required' USING ERRCODE = '42501';
  END IF;

  -- Exceptions propagate: the whole cron transaction rolls back and no ping is
  -- sent.
  PERFORM private.rollover_fiscal_year();

  v_today := (pg_catalog.statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;
  SELECT pg_catalog.count(*) = 1 INTO v_healthy
  FROM public.fiscal_years AS fy
  WHERE fy.is_current IS TRUE
    AND fy.start_date <= v_today
    AND fy.end_date >= v_today;

  SELECT pg_catalog.btrim(ds.decrypted_secret) INTO v_url
  FROM vault.decrypted_secrets AS ds
  WHERE ds.name = 'healthchecks_fiscal_year_ping_url';
  IF v_url IS NULL OR v_url !~ '^https://' THEN
    -- Never include the URL (or whether a malformed one exists) in the message.
    RAISE NOTICE 'Fiscal-year heartbeat skipped: no usable Vault secret';
    RETURN v_healthy;
  END IF;

  BEGIN
    PERFORM net.http_get(
      url := v_url || CASE WHEN v_healthy THEN '' ELSE '/fail' END,
      timeout_milliseconds := 10000
    );
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'fiscal-year heartbeat enqueue failed (%)', SQLSTATE;
  END;

  RETURN v_healthy;
END;
$function$;

ALTER FUNCTION private.run_fiscal_year_rollover() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.run_fiscal_year_rollover()
  FROM PUBLIC, anon, authenticated, service_role;

DO $$
DECLARE
  j bigint;
  v_timezone text;
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION 'Run scheduler migration as postgres';
  END IF;
  v_timezone := pg_catalog.current_setting('cron.timezone', true);
  IF v_timezone IS NULL OR v_timezone NOT IN ('UTC', 'GMT') THEN
    RAISE EXCEPTION 'cron.timezone must be UTC or GMT; found %', coalesce(v_timezone, '<unset>');
  END IF;

  FOR j IN
    SELECT jobid FROM cron.job WHERE jobname = 'update-fiscal-year'
  LOOP
    PERFORM cron.unschedule(j);
  END LOOP;

  PERFORM cron.schedule(
    'update-fiscal-year',
    '0 15 * * *',
    'SELECT private.run_fiscal_year_rollover();'
  );
END;
$$;

COMMIT;
