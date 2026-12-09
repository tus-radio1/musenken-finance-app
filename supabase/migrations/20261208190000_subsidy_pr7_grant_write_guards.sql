-- Issue #90 PR7 stage 7c: close the remaining direct writes to subsidy grant
-- transactions. Spec: .claude/docs/plans/subsidy-pr7-spec.md section 9.
--
-- Deploy only after the 7b application, whose grant operations go through the
-- 7a RPCs and whose ordinary transaction actions refuse grant rows. Once this
-- runs, for Data API callers (current_user authenticated or anon) and any
-- transaction that has at least one grant link -- pending, received, rejected
-- or soft-deleted history alike:
--   * physical DELETE is refused;
--   * UPDATE may change only remarks. version and updated_at are excluded
--     from the comparison, following the PR5c purchase guard precedent:
--     version is managed by zz_transactions_version (which still refuses
--     every caller-supplied version), while updated_at is NOT set by any
--     trigger on transactions -- it stays caller-settable bookkeeping, not
--     business data, and the application does not read it. Every other
--     column, including columns added later, is compared through the full
--     row, so unchanged values in a full-row payload pass and anything else
--     raises 42501 subsidy_grant_rpc_required_for_write.
-- The trigger name sorts before every other BEFORE trigger on transactions,
-- so this stable key precedes the older PR4 grant rejections (T3/T4/T5) and
-- the 7a received-grant immutability error. The guard reads link existence
-- through a definer helper that takes no locks, so a refused write never
-- reaches the PR4 item FOR SHARE locking.
--
-- The bypass is current_user only: the grant RPCs (SECURITY DEFINER, owner
-- postgres), migrations and service_role keep their own execution identity.
-- No JWT claim or application setting is consulted. Unlinked income and
-- purchase-linked transactions keep their behaviour (PR5c guard unchanged).
-- Links keep no API write privilege or policy (asserted below). No business
-- row is changed and the feature flag is not touched (asserted 'false').

BEGIN;

DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR7c must not run with the linked ledger flag enabled';
  END IF;
END;
$assert$;

-- ---------------------------------------------------------------------------
-- 1. Link-existence helper (definer: RLS must not hide a grant link)
-- ---------------------------------------------------------------------------
-- Counts every grant link of the transaction regardless of the transaction's
-- approval state or soft deletion, so rejected and deleted grant history is
-- protected like live grants. A grant link is only ever created together with
-- its transaction by create_subsidy_grant, so link existence cannot change
-- under an existing row and no lock is needed.
CREATE FUNCTION private.transaction_has_any_grant_link(p_transaction_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.subsidy_item_links AS l
    WHERE l.transaction_id = p_transaction_id
      AND l.role = 'grant'
  );
$$;

ALTER FUNCTION private.transaction_has_any_grant_link(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.transaction_has_any_grant_link(uuid)
  FROM PUBLIC, anon, authenticated, service_role;
-- Called from the SECURITY INVOKER guard below as the Data API role. The
-- private schema is not exposed through the Data API.
GRANT EXECUTE ON FUNCTION private.transaction_has_any_grant_link(uuid)
  TO authenticated, anon;

-- ---------------------------------------------------------------------------
-- 2. Early Data API guard for grant transactions
-- ---------------------------------------------------------------------------
-- SECURITY INVOKER so current_user is the caller's role: the definer grant
-- RPCs run as postgres and pass.
CREATE FUNCTION private.guard_subsidy_grant_direct_writes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN
    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    IF private.transaction_has_any_grant_link(OLD.id) THEN
      RAISE EXCEPTION 'subsidy_grant_rpc_required_for_write' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;

  -- remarks-only and no-op updates pass without a link lookup.
  IF (pg_catalog.to_jsonb(NEW) - ARRAY['remarks', 'version', 'updated_at'])
     = (pg_catalog.to_jsonb(OLD) - ARRAY['remarks', 'version', 'updated_at'])
  THEN
    RETURN NEW;
  END IF;

  IF private.transaction_has_any_grant_link(OLD.id) THEN
    RAISE EXCEPTION 'subsidy_grant_rpc_required_for_write' USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_subsidy_grant_direct_writes() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_grant_direct_writes()
  FROM PUBLIC, anon, authenticated, service_role;

-- "a_" sorts before guard_received_subsidy_grant, guard_transactions_subsidy_links,
-- guard_transactions_write, reject_claimed_transaction_receipt,
-- subsidy_purchase_direct_write_guard and zz_transactions_version.
CREATE TRIGGER a_guard_subsidy_grant_direct_writes
  BEFORE UPDATE OR DELETE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_grant_direct_writes();

-- ---------------------------------------------------------------------------
-- 3. Post-conditions
-- ---------------------------------------------------------------------------
DO $verify$
DECLARE
  v_first_before text;
BEGIN
  SELECT t.tgname INTO v_first_before
  FROM pg_catalog.pg_trigger AS t
  WHERE t.tgrelid = 'public.transactions'::regclass
    AND NOT t.tgisinternal
    AND (t.tgtype & 2) = 2
  ORDER BY t.tgname COLLATE "C"
  LIMIT 1;
  IF v_first_before IS DISTINCT FROM 'a_guard_subsidy_grant_direct_writes' THEN
    RAISE EXCEPTION 'PR7c grant guard must be the first BEFORE trigger on transactions';
  END IF;

  -- Links stay writable only by trusted RPC code.
  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_class AS c,
         LATERAL pg_catalog.aclexplode(c.relacl) AS a
    WHERE c.oid = 'public.subsidy_item_links'::regclass
      AND (a.grantee = 0 OR a.grantee IN (
        SELECT r.oid FROM pg_catalog.pg_roles AS r
        WHERE r.rolname IN ('anon', 'authenticated', 'service_role')))
      AND a.privilege_type IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')
  ) THEN
    RAISE EXCEPTION 'PR7c expects no API write privilege on subsidy_item_links';
  END IF;
  -- Column-level grants live in pg_attribute.attacl, not in relacl.
  IF EXISTS (
    SELECT 1
    FROM pg_catalog.pg_attribute AS att,
         LATERAL pg_catalog.aclexplode(att.attacl) AS a
    WHERE att.attrelid = 'public.subsidy_item_links'::regclass
      AND att.attnum > 0
      AND NOT att.attisdropped
      AND (a.grantee = 0 OR a.grantee IN (
        SELECT r.oid FROM pg_catalog.pg_roles AS r
        WHERE r.rolname IN ('anon', 'authenticated', 'service_role')))
      AND a.privilege_type IN ('INSERT', 'UPDATE')
  ) THEN
    RAISE EXCEPTION 'PR7c expects no API column write privilege on subsidy_item_links';
  END IF;
  -- A permissive FOR ALL policy also admits writes; restrictive ones only
  -- narrow access (temp_password_gate_subsidy_item_links is restrictive).
  IF EXISTS (
    SELECT 1 FROM pg_catalog.pg_policies AS p
    WHERE p.schemaname = 'public' AND p.tablename = 'subsidy_item_links'
      AND p.cmd IN ('ALL', 'INSERT', 'UPDATE', 'DELETE')
      AND p.permissive = 'PERMISSIVE'
  ) THEN
    RAISE EXCEPTION 'PR7c expects no write policy on subsidy_item_links';
  END IF;

  IF (SELECT sc.value FROM public.system_config AS sc
      WHERE sc.key = 'subsidy_linked_ledger_enabled') IS DISTINCT FROM 'false'
  THEN
    RAISE EXCEPTION 'PR7c must leave the linked ledger flag false';
  END IF;
END;
$verify$;

COMMIT;
