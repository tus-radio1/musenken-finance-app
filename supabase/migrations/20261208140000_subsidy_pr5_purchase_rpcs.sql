-- Issue #90, PR5a: subsidy purchase path (additive database stage).
-- Spec: .claude/docs/plans/subsidy-pr5-spec.md sections 3-5.
--
-- Compatible with the currently deployed application: the new columns have
-- constant defaults, ordinary transaction writes keep working (they only
-- receive database-managed versions), the feature flag stays 'false', and the
-- five purchase RPCs are new objects. Direct linked-purchase writes are closed
-- later by PR5c (20261208150000).
--
-- Locking contract for every RPC below: the target transaction first, then
-- the subsidy items it touches in ascending id order. No function locks a
-- transaction after it holds an item lock. Conflicts raise 55000, never a
-- class-40 SQLSTATE (PostgREST retries those forever).

BEGIN;

-- ---------------------------------------------------------------------------
-- 3.1 Versions and purchase revisions
-- ---------------------------------------------------------------------------

ALTER TABLE public.transactions
  ADD COLUMN version integer NOT NULL DEFAULT 1
    CONSTRAINT transactions_version_positive CHECK (version > 0),
  ADD COLUMN subsidy_purchase_revision integer NOT NULL DEFAULT 0
    CONSTRAINT transactions_subsidy_purchase_revision_nonnegative
    CHECK (subsidy_purchase_revision >= 0);

ALTER TABLE public.subsidy_items
  ADD COLUMN purchase_revision integer NOT NULL DEFAULT 0
    CONSTRAINT subsidy_items_purchase_revision_nonnegative
    CHECK (purchase_revision >= 0);

COMMENT ON COLUMN public.transactions.version IS
  'Optimistic concurrency version. Incremented by the database for every substantive transaction update.';
COMMENT ON COLUMN public.transactions.subsidy_purchase_revision IS
  'Incremented by the subsidy purchase RPCs when only the allocation of a purchase changes, so that the transaction version reflects it.';
COMMENT ON COLUMN public.subsidy_items.purchase_revision IS
  'Incremented by the subsidy purchase RPCs whenever the purchase aggregate of the item changes.';

CREATE FUNCTION private.guard_and_bump_transaction_version()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.version IS DISTINCT FROM 1 THEN
      RAISE EXCEPTION 'transaction_version_managed_by_database'
        USING ERRCODE = '42501';
    END IF;
    IF NEW.subsidy_purchase_revision IS DISTINCT FROM 0 THEN
      RAISE EXCEPTION 'subsidy_purchase_rpc_required'
        USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  -- Nobody sets the version, trusted RPC code included.
  IF NEW.version IS DISTINCT FROM OLD.version THEN
    RAISE EXCEPTION 'transaction_version_managed_by_database'
      USING ERRCODE = '42501';
  END IF;

  -- Only the purchase RPCs (running as their owner) move the revision.
  IF NEW.subsidy_purchase_revision IS DISTINCT FROM OLD.subsidy_purchase_revision
    AND current_user IN ('authenticated', 'anon', 'service_role')
  THEN
    RAISE EXCEPTION 'subsidy_purchase_rpc_required'
      USING ERRCODE = '42501';
  END IF;

  IF (pg_catalog.to_jsonb(NEW) - 'version' - 'updated_at')
      IS DISTINCT FROM
     (pg_catalog.to_jsonb(OLD) - 'version' - 'updated_at') THEN
    NEW.version := OLD.version + 1;
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_and_bump_transaction_version() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_and_bump_transaction_version()
  FROM PUBLIC, anon, authenticated, service_role;

-- Same-kind triggers run in name order: this runs after the PR4 link guard,
-- the #94 write guard and the receipt-claim check, so their comparisons see
-- the caller's row before the database computes the version.
CREATE TRIGGER zz_transactions_version
  BEFORE INSERT OR UPDATE ON public.transactions
  FOR EACH ROW
  EXECUTE FUNCTION private.guard_and_bump_transaction_version();

CREATE FUNCTION private.guard_subsidy_items_purchase_revision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.purchase_revision IS DISTINCT FROM 0 THEN
      RAISE EXCEPTION 'subsidy_purchase_rpc_required'
        USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.purchase_revision IS DISTINCT FROM OLD.purchase_revision
    AND current_user IN ('authenticated', 'anon', 'service_role')
  THEN
    RAISE EXCEPTION 'subsidy_purchase_rpc_required'
      USING ERRCODE = '42501';
  END IF;

  RETURN NEW;
END;
$$;

ALTER FUNCTION private.guard_subsidy_items_purchase_revision() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_purchase_revision()
  FROM PUBLIC, anon, authenticated, service_role;

-- Runs before zz_subsidy_items_version, which then bumps the item version
-- once for the revision change.
CREATE TRIGGER guard_subsidy_items_purchase_revision
  BEFORE INSERT OR UPDATE ON public.subsidy_items
  FOR EACH ROW
  EXECUTE FUNCTION private.guard_subsidy_items_purchase_revision();

-- ---------------------------------------------------------------------------
-- 3.2 Create idempotency records (no client access of any kind)
-- ---------------------------------------------------------------------------

CREATE TABLE private.subsidy_purchase_requests (
  transaction_id  uuid PRIMARY KEY,
  actor_id        uuid NOT NULL,
  request_payload jsonb NOT NULL,
  result_payload  jsonb NOT NULL,
  created_at      timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.subsidy_purchase_requests OWNER TO postgres;
REVOKE ALL ON TABLE private.subsidy_purchase_requests
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.subsidy_purchase_requests IS
  'Successful record_subsidy_purchase requests (normalized business payload and result) for same-UUID retries.';

-- ---------------------------------------------------------------------------
-- Private helpers. All are owned by postgres, run inside the SECURITY
-- DEFINER RPCs and are not executable by any API role.
-- ---------------------------------------------------------------------------

-- Authenticated, active, non-Tier-7 actor without a pending password change.
CREATE FUNCTION private.subsidy_purchase_actor()
RETURNS TABLE (actor_id uuid, is_admin boolean, is_accounting boolean)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
BEGIN
  IF v_actor IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'subsidy_auth_required' USING ERRCODE = '42501';
  END IF;
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'subsidy_password_change_required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles AS profile
    WHERE profile.id = v_actor AND profile.deleted_at IS NULL
  ) OR public.is_tier7() THEN
    RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
  END IF;

  RETURN QUERY SELECT v_actor, public.is_admin(), public.has_role('会計');
END;
$$;

CREATE FUNCTION private.subsidy_purchase_is_uuid(p_value jsonb)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_catalog.jsonb_typeof(p_value) = 'string'
    AND (p_value #>> '{}') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$';
$$;

-- Positive (or, with p_allow_zero, non-negative) integer yen up to int4 max.
CREATE FUNCTION private.subsidy_purchase_is_yen(p_value jsonb, p_allow_zero boolean)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_catalog.jsonb_typeof(p_value) = 'number'
    AND (
      (p_value #>> '{}') ~ '^[1-9][0-9]{0,9}$'
      OR (p_allow_zero AND (p_value #>> '{}') = '0')
    )
    AND (p_value #>> '{}')::numeric <= 2147483647;
$$;

-- p_purchase (create) or p_changes (update). Unknown keys are refused.
CREATE FUNCTION private.subsidy_purchase_parse_purchase(p_input jsonb, p_create boolean)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_key text;
  v_allowed text[];
  v_out jsonb := '{}'::jsonb;
  v_text text;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'object' THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  v_allowed := CASE WHEN p_create
    THEN ARRAY['date', 'amount', 'accounting_group_id', 'description',
               'receipt_url', 'remarks', 'financial_account_id']
    ELSE ARRAY['date', 'amount', 'description', 'receipt_url', 'remarks',
               'financial_account_id']
  END;
  FOR v_key IN SELECT keys.key FROM pg_catalog.jsonb_object_keys(p_input) AS keys(key)
  LOOP
    IF NOT (v_key = ANY (v_allowed)) THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
  END LOOP;

  IF p_create AND NOT (p_input ?& ARRAY['date', 'amount', 'accounting_group_id', 'description']) THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  IF p_input ? 'date' THEN
    v_text := p_input ->> 'date';
    IF pg_catalog.jsonb_typeof(p_input -> 'date') IS DISTINCT FROM 'string'
      OR v_text !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
      OR pg_catalog.to_char(v_text::date, 'YYYY-MM-DD') <> v_text
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object('date', v_text);
  END IF;

  IF p_input ? 'amount' THEN
    IF NOT private.subsidy_purchase_is_yen(p_input -> 'amount', false) THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object('amount', (p_input ->> 'amount')::integer);
  END IF;

  IF p_input ? 'accounting_group_id' THEN
    IF NOT private.subsidy_purchase_is_uuid(p_input -> 'accounting_group_id') THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object(
      'accounting_group_id', (p_input ->> 'accounting_group_id')::uuid);
  END IF;

  IF p_input ? 'description' THEN
    v_text := pg_catalog.btrim(p_input ->> 'description');
    IF pg_catalog.jsonb_typeof(p_input -> 'description') IS DISTINCT FROM 'string'
      OR v_text = '' OR pg_catalog.char_length(v_text) > 1000
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object('description', v_text);
  END IF;

  IF p_create AND NOT p_input ? 'receipt_url' THEN
    RAISE EXCEPTION 'subsidy_receipt_required' USING ERRCODE = '22023';
  END IF;
  IF p_input ? 'receipt_url' THEN
    IF pg_catalog.jsonb_typeof(p_input -> 'receipt_url') = 'null'
      OR pg_catalog.btrim(COALESCE(p_input ->> 'receipt_url', '')) = ''
    THEN
      RAISE EXCEPTION 'subsidy_receipt_required' USING ERRCODE = '22023';
    END IF;
    IF pg_catalog.jsonb_typeof(p_input -> 'receipt_url') IS DISTINCT FROM 'string'
      OR pg_catalog.char_length(p_input ->> 'receipt_url') > 1024
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object('receipt_url', p_input ->> 'receipt_url');
  END IF;

  IF p_input ? 'remarks' THEN
    IF pg_catalog.jsonb_typeof(p_input -> 'remarks') NOT IN ('string', 'null')
      OR pg_catalog.char_length(COALESCE(p_input ->> 'remarks', '')) > 2000
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object('remarks', p_input -> 'remarks');
  END IF;

  -- An explicit null wallet on create means "use the default" for privileged
  -- callers (non-privileged callers are refused on the raw key by the RPCs).
  -- On update only remarks may be null, so a null wallet is refused.
  IF NOT p_create
    AND p_input ? 'financial_account_id'
    AND pg_catalog.jsonb_typeof(p_input -> 'financial_account_id') = 'null'
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  IF p_input ? 'financial_account_id'
    AND pg_catalog.jsonb_typeof(p_input -> 'financial_account_id') IS DISTINCT FROM 'null'
  THEN
    IF NOT private.subsidy_purchase_is_uuid(p_input -> 'financial_account_id') THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_out := v_out || pg_catalog.jsonb_build_object(
      'financial_account_id', (p_input ->> 'financial_account_id')::uuid);
  END IF;

  RETURN v_out;
END;
$$;

-- Complete allocation set, returned in canonical item-id order. At least one
-- entry; quantities keep at most three decimals (never rounded silently).
CREATE FUNCTION private.subsidy_purchase_parse_allocations(p_input jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_element jsonb;
  v_key text;
  v_quantity numeric;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(p_input) = 0
    OR pg_catalog.jsonb_array_length(p_input) > 100
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  FOR v_element IN SELECT elements.value FROM pg_catalog.jsonb_array_elements(p_input) AS elements(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_element) IS DISTINCT FROM 'object'
      OR NOT (v_element ?& ARRAY['subsidy_item_id', 'allocated_amount'])
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    FOR v_key IN SELECT keys.key FROM pg_catalog.jsonb_object_keys(v_element) AS keys(key)
    LOOP
      IF NOT (v_key = ANY (ARRAY['subsidy_item_id', 'allocated_amount', 'actual_quantity',
                                 'actual_unit_price', 'purchase_note'])) THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;
    END LOOP;

    IF NOT private.subsidy_purchase_is_uuid(v_element -> 'subsidy_item_id')
      OR NOT private.subsidy_purchase_is_yen(v_element -> 'allocated_amount', false)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    v_quantity := NULL;
    IF pg_catalog.jsonb_typeof(v_element -> 'actual_quantity') IS NOT NULL
      AND pg_catalog.jsonb_typeof(v_element -> 'actual_quantity') <> 'null'
    THEN
      IF pg_catalog.jsonb_typeof(v_element -> 'actual_quantity') <> 'number' THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;
      v_quantity := (v_element ->> 'actual_quantity')::numeric;
      IF v_quantity <= 0 OR v_quantity >= 1000000000
        OR v_quantity <> pg_catalog.round(v_quantity, 3)
      THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      END IF;
      v_quantity := pg_catalog.round(v_quantity, 3);
    END IF;

    IF pg_catalog.jsonb_typeof(v_element -> 'actual_unit_price') IS NOT NULL
      AND pg_catalog.jsonb_typeof(v_element -> 'actual_unit_price') <> 'null'
      AND NOT private.subsidy_purchase_is_yen(v_element -> 'actual_unit_price', true)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    IF pg_catalog.jsonb_typeof(v_element -> 'purchase_note') IS NOT NULL
      AND pg_catalog.jsonb_typeof(v_element -> 'purchase_note') <> 'null'
      AND (pg_catalog.jsonb_typeof(v_element -> 'purchase_note') <> 'string'
           OR pg_catalog.char_length(v_element ->> 'purchase_note') > 500)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    v_rows := v_rows || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'subsidy_item_id', (v_element ->> 'subsidy_item_id')::uuid,
      'allocated_amount', (v_element ->> 'allocated_amount')::integer,
      'actual_quantity', v_quantity,
      'actual_unit_price', (v_element ->> 'actual_unit_price')::integer,
      'purchase_note', v_element ->> 'purchase_note'
    ));
  END LOOP;

  IF (SELECT count(DISTINCT rows.value ->> 'subsidy_item_id')
      FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value))
    <> pg_catalog.jsonb_array_length(v_rows)
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  RETURN (
    SELECT pg_catalog.jsonb_agg(rows.value ORDER BY (rows.value ->> 'subsidy_item_id')::uuid)
    FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value)
  );
END;
$$;

-- [{id, status, version}] with unique ids, returned in id order.
CREATE FUNCTION private.subsidy_purchase_parse_expected(p_input jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_element jsonb;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(p_input) > 200
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  FOR v_element IN SELECT elements.value FROM pg_catalog.jsonb_array_elements(p_input) AS elements(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_element) IS DISTINCT FROM 'object'
      OR (SELECT pg_catalog.array_agg(keys.key ORDER BY keys.key)
          FROM pg_catalog.jsonb_object_keys(v_element) AS keys(key))
         IS DISTINCT FROM ARRAY['id', 'status', 'version']
      OR NOT private.subsidy_purchase_is_uuid(v_element -> 'id')
      OR pg_catalog.jsonb_typeof(v_element -> 'status') IS DISTINCT FROM 'string'
      OR NOT ((v_element ->> 'status') = ANY (pg_catalog.enum_range(NULL::public.subsidy_status)::text[]))
      OR NOT private.subsidy_purchase_is_yen(v_element -> 'version', false)
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_rows := v_rows || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'id', (v_element ->> 'id')::uuid,
      'status', v_element ->> 'status',
      'version', (v_element ->> 'version')::integer
    ));
  END LOOP;

  IF (SELECT count(DISTINCT rows.value ->> 'id')
      FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value))
    <> pg_catalog.jsonb_array_length(v_rows)
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  RETURN COALESCE((
    SELECT pg_catalog.jsonb_agg(rows.value ORDER BY (rows.value ->> 'id')::uuid)
    FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value)
  ), '[]'::jsonb);
END;
$$;

-- [{subsidy_item_id, partial_purchase_confirmed}] with unique ids, id order.
CREATE FUNCTION private.subsidy_purchase_parse_confirmations(p_input jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_element jsonb;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(p_input) > 100
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  FOR v_element IN SELECT elements.value FROM pg_catalog.jsonb_array_elements(p_input) AS elements(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_element) IS DISTINCT FROM 'object'
      OR (SELECT pg_catalog.array_agg(keys.key ORDER BY keys.key)
          FROM pg_catalog.jsonb_object_keys(v_element) AS keys(key))
         IS DISTINCT FROM ARRAY['partial_purchase_confirmed', 'subsidy_item_id']
      OR NOT private.subsidy_purchase_is_uuid(v_element -> 'subsidy_item_id')
      OR pg_catalog.jsonb_typeof(v_element -> 'partial_purchase_confirmed') IS DISTINCT FROM 'boolean'
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_rows := v_rows || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'subsidy_item_id', (v_element ->> 'subsidy_item_id')::uuid,
      'partial_purchase_confirmed', (v_element ->> 'partial_purchase_confirmed')::boolean
    ));
  END LOOP;

  IF (SELECT count(DISTINCT rows.value ->> 'subsidy_item_id')
      FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value))
    <> pg_catalog.jsonb_array_length(v_rows)
  THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;

  RETURN COALESCE((
    SELECT pg_catalog.jsonb_agg(rows.value ORDER BY (rows.value ->> 'subsidy_item_id')::uuid)
    FROM pg_catalog.jsonb_array_elements(v_rows) AS rows(value)
  ), '[]'::jsonb);
END;
$$;

CREATE FUNCTION private.subsidy_purchase_parse_reason(p_reason text)
RETURNS text
LANGUAGE plpgsql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_reason text := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
BEGIN
  IF pg_catalog.char_length(COALESCE(v_reason, '')) > 1000 THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  RETURN v_reason;
END;
$$;

-- The one configured fiscal year containing the date; anything else fails.
CREATE FUNCTION private.subsidy_purchase_fiscal_year(p_date date)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_count bigint;
  v_year integer;
BEGIN
  SELECT count(*), min(fy.year) INTO v_count, v_year
  FROM public.fiscal_years AS fy
  WHERE fy.start_date <= p_date AND fy.end_date >= p_date;
  IF v_count IS DISTINCT FROM 1::bigint THEN
    RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
  END IF;
  RETURN v_year;
END;
$$;

-- Null or unknown years count as past (fail closed).
CREATE FUNCTION private.subsidy_purchase_year_is_current(p_year integer)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE((
    SELECT fy.is_current IS TRUE FROM public.fiscal_years AS fy WHERE fy.year = p_year
  ), false);
$$;

-- Confirmed purchase: approved or refunded; legacy accepted / receipt_received
-- only with a recorded approver and approval time. pending, rejected and the
-- income-only received are never confirmed.
CREATE FUNCTION private.subsidy_purchase_is_confirmed(
  p_status public.approval_status,
  p_approved_by uuid,
  p_approved_at timestamptz
)
RETURNS boolean
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT CASE p_status
    WHEN 'approved'::public.approval_status THEN true
    WHEN 'refunded'::public.approval_status THEN true
    WHEN 'accepted'::public.approval_status THEN p_approved_by IS NOT NULL AND p_approved_at IS NOT NULL
    WHEN 'receipt_received'::public.approval_status THEN p_approved_by IS NOT NULL AND p_approved_at IS NOT NULL
    WHEN 'pending'::public.approval_status THEN false
    WHEN 'rejected'::public.approval_status THEN false
    WHEN 'received'::public.approval_status THEN false
    ELSE false
  END;
$$;

-- Equivalent of the restrictive transactions SELECT policy for a non-Tier-7
-- active member (Tier 7 actors never reach the RPC bodies).
CREATE FUNCTION private.subsidy_purchase_tx_visible(
  p_created_by uuid,
  p_group_id uuid,
  p_deleted_at timestamptz,
  p_actor uuid,
  p_is_admin boolean
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT p_deleted_at IS NULL
    AND (p_is_admin OR p_created_by = p_actor OR public.can_read_group(p_group_id));
$$;

-- Current purchase allocations in the same canonical shape as the parser.
CREATE FUNCTION private.subsidy_purchase_current_allocations(p_transaction_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'subsidy_item_id', l.subsidy_item_id,
      'allocated_amount', l.allocated_amount,
      'actual_quantity', l.actual_quantity,
      'actual_unit_price', l.actual_unit_price,
      'purchase_note', l.purchase_note
    ) ORDER BY l.subsidy_item_id), '[]'::jsonb)
  FROM public.subsidy_item_links AS l
  WHERE l.transaction_id = p_transaction_id AND l.role = 'purchase';
$$;

CREATE FUNCTION private.subsidy_purchase_allocation_ids(p_allocations jsonb)
RETURNS uuid[]
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE(pg_catalog.array_agg(DISTINCT (rows.value ->> 'subsidy_item_id')::uuid), '{}'::uuid[])
  FROM pg_catalog.jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS rows(value);
$$;

-- Item ids whose pair was added, removed or changed between two allocation
-- sets (both in canonical shape).
CREATE FUNCTION private.subsidy_purchase_changed_item_ids(p_current jsonb, p_proposed jsonb)
RETURNS uuid[]
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  WITH cur AS (
    SELECT (rows.value ->> 'subsidy_item_id')::uuid AS id, rows.value AS row_value
    FROM pg_catalog.jsonb_array_elements(COALESCE(p_current, '[]'::jsonb)) AS rows(value)
  ), proposed AS (
    SELECT (rows.value ->> 'subsidy_item_id')::uuid AS id, rows.value AS row_value
    FROM pg_catalog.jsonb_array_elements(COALESCE(p_proposed, '[]'::jsonb)) AS rows(value)
  )
  SELECT COALESCE(pg_catalog.array_agg(DISTINCT COALESCE(cur.id, proposed.id)), '{}'::uuid[])
  FROM cur FULL JOIN proposed ON proposed.id = cur.id
  WHERE cur.id IS NULL OR proposed.id IS NULL OR cur.row_value <> proposed.row_value;
$$;

-- A received grant on a live transaction freezes the item (as in PR4).
CREATE FUNCTION private.subsidy_purchase_item_frozen(
  p_item_id uuid,
  p_status public.subsidy_status,
  p_filing_locked boolean
)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT p_filing_locked
    OR p_status IN ('paid'::public.subsidy_status, 'receipt_submitted'::public.subsidy_status)
    OR EXISTS (
      SELECT 1
      FROM public.subsidy_item_links AS gl
      JOIN public.transactions AS gt ON gt.id = gl.transaction_id
      WHERE gl.subsidy_item_id = p_item_id
        AND gl.role = 'grant'
        AND gt.deleted_at IS NULL
        AND gt.approval_status = 'received'
    );
$$;

-- Locks the items FOR UPDATE in id order (callers already hold the target
-- transaction) and then, in a new statement, requires every one to exist and
-- be readable by the actor under the item SELECT policy.
-- True when every id names a live item the actor may currently read.
CREATE FUNCTION private.subsidy_purchase_items_visible(p_ids uuid[], p_actor uuid, p_is_admin boolean)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT (
    SELECT count(DISTINCT si.id)
    FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids)
      AND si.deleted_at IS NULL
      AND (p_is_admin OR si.applicant_id = p_actor
           OR public.can_read_group(si.accounting_group_id)
           OR public.is_accounting_or_admin())
  ) = (
    SELECT count(DISTINCT ids.id) FROM pg_catalog.unnest(p_ids) AS ids(id)
  );
$$;

CREATE FUNCTION private.subsidy_purchase_lock_items(p_ids uuid[], p_actor uuid, p_is_admin boolean)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  PERFORM 1
  FROM public.subsidy_items AS si
  WHERE si.id = ANY (p_ids)
  ORDER BY si.id
  FOR UPDATE;

  IF NOT private.subsidy_purchase_items_visible(p_ids, p_actor, p_is_admin) THEN
    RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
  END IF;
END;
$$;

-- The expected set must cover exactly the given ids, with matching status
-- and version (read after the locks were granted).
CREATE FUNCTION private.subsidy_purchase_check_expected(p_expected jsonb, p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF private.subsidy_purchase_allocation_ids(
      (SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object('subsidy_item_id', rows.value -> 'id')), '[]'::jsonb)
       FROM pg_catalog.jsonb_array_elements(p_expected) AS rows(value))
    ) IS DISTINCT FROM (
      SELECT COALESCE(pg_catalog.array_agg(DISTINCT ids.id), '{}'::uuid[])
      FROM pg_catalog.unnest(p_ids) AS ids(id)
    )
  THEN
    RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM pg_catalog.jsonb_array_elements(p_expected) AS rows(value)
    LEFT JOIN public.subsidy_items AS si ON si.id = (rows.value ->> 'id')::uuid
    WHERE si.id IS NULL
      OR si.status::text IS DISTINCT FROM rows.value ->> 'status'
      OR si.version IS DISTINCT FROM (rows.value ->> 'version')::integer
  ) THEN
    RAISE EXCEPTION 'subsidy_status_conflict' USING ERRCODE = '55000';
  END IF;
END;
$$;

-- Strictest item condition for any purchase change touching these items:
-- filed / locked / paid / received grant freezes; receipt_received needs the
-- PR6 path first.
CREATE FUNCTION private.subsidy_purchase_assert_items_mutable(p_ids uuid[])
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids)
      AND private.subsidy_purchase_item_frozen(si.id, si.status, si.filing_locked)
  ) THEN
    RAISE EXCEPTION 'subsidy_purchase_locked' USING ERRCODE = '42501';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids) AND si.status = 'receipt_received'
  ) THEN
    RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
  END IF;
END;
$$;

-- Items whose allocation pair is added, changed or removed: live, linked,
-- 審査通過 (approved) and in the purchase's accounting group (Q2 = A).
CREATE FUNCTION private.subsidy_purchase_assert_items_allocatable(p_ids uuid[], p_group_id uuid)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids)
      AND (si.ledger_mode IS DISTINCT FROM 'linked' OR si.status IS DISTINCT FROM 'approved')
  ) THEN
    RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids) AND si.accounting_group_id IS DISTINCT FROM p_group_id
  ) THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
END;
$$;

-- PR2 rule: changing a past-year item requires admin.
CREATE FUNCTION private.subsidy_purchase_assert_items_year(p_ids uuid[], p_is_admin boolean)
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF NOT p_is_admin AND EXISTS (
    SELECT 1 FROM public.subsidy_items AS si
    WHERE si.id = ANY (p_ids)
      AND NOT private.subsidy_purchase_year_is_current(si.fiscal_year_id)
  ) THEN
    RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
  END IF;
END;
$$;

CREATE FUNCTION private.subsidy_purchase_item_states(p_ids uuid[])
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'id', si.id, 'status', si.status, 'version', si.version
    ) ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items AS si
  WHERE si.id = ANY (p_ids);
$$;

-- One revision bump per affected item (the PR2 trigger then bumps its
-- version once). Returns the resulting {id, status, version} list.
CREATE FUNCTION private.subsidy_purchase_bump_items(p_ids uuid[])
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_rows jsonb;
BEGIN
  WITH updated AS (
    UPDATE public.subsidy_items AS si
    SET purchase_revision = si.purchase_revision + 1,
        updated_at = pg_catalog.now()
    WHERE si.id = ANY (p_ids)
    RETURNING si.id, si.status, si.version
  )
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
      'id', updated.id, 'status', updated.status, 'version', updated.version
    ) ORDER BY updated.id), '[]'::jsonb)
  INTO v_rows
  FROM updated;
  RETURN v_rows;
END;
$$;

-- Applies a complete allocation set to a purchase: removed pairs are
-- deleted, changed pairs updated and new pairs inserted (created_by = actor).
CREATE FUNCTION private.subsidy_purchase_apply_allocations(
  p_transaction_id uuid,
  p_current jsonb,
  p_proposed jsonb,
  p_actor uuid
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  DELETE FROM public.subsidy_item_links AS l
  WHERE l.transaction_id = p_transaction_id
    AND l.role = 'purchase'
    AND NOT (l.subsidy_item_id = ANY (private.subsidy_purchase_allocation_ids(p_proposed)));

  UPDATE public.subsidy_item_links AS l
  SET allocated_amount = proposed.allocated_amount,
      actual_quantity = proposed.actual_quantity,
      actual_unit_price = proposed.actual_unit_price,
      purchase_note = proposed.purchase_note,
      updated_at = pg_catalog.now()
  FROM pg_catalog.jsonb_to_recordset(p_proposed) AS proposed(
    subsidy_item_id uuid, allocated_amount integer, actual_quantity numeric,
    actual_unit_price integer, purchase_note text
  )
  WHERE l.transaction_id = p_transaction_id
    AND l.role = 'purchase'
    AND l.subsidy_item_id = proposed.subsidy_item_id
    AND ROW(l.allocated_amount, l.actual_quantity, l.actual_unit_price, l.purchase_note)
      IS DISTINCT FROM
      ROW(proposed.allocated_amount, proposed.actual_quantity, proposed.actual_unit_price, proposed.purchase_note);

  INSERT INTO public.subsidy_item_links (
    subsidy_item_id, transaction_id, role, allocated_amount, actual_quantity,
    actual_unit_price, purchase_note, created_by
  )
  SELECT proposed.subsidy_item_id, p_transaction_id, 'purchase', proposed.allocated_amount,
    proposed.actual_quantity, proposed.actual_unit_price, proposed.purchase_note, p_actor
  FROM pg_catalog.jsonb_to_recordset(p_proposed) AS proposed(
    subsidy_item_id uuid, allocated_amount integer, actual_quantity numeric,
    actual_unit_price integer, purchase_note text
  )
  WHERE NOT (proposed.subsidy_item_id = ANY (private.subsidy_purchase_allocation_ids(p_current)))
  ORDER BY proposed.subsidy_item_id;
END;
$$;

CREATE FUNCTION private.subsidy_purchase_allocation_total(p_allocations jsonb)
RETURNS bigint
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT COALESCE(sum((rows.value ->> 'allocated_amount')::bigint), 0)::bigint
  FROM pg_catalog.jsonb_array_elements(COALESCE(p_allocations, '[]'::jsonb)) AS rows(value);
$$;

-- One semantic audit event per mutation, in the PR2 metadata convention.
-- Its failure aborts the whole RPC.
CREATE FUNCTION private.subsidy_purchase_audit(
  p_operation text,
  p_transaction_id uuid,
  p_action text,
  p_actor uuid,
  p_old jsonb,
  p_new jsonb,
  p_metadata jsonb
)
RETURNS void
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  INSERT INTO public.audit_logs (
    table_name, record_id, action, old_data, new_data, changed_by,
    source, actor_kind, operation_id
  ) VALUES (
    'transactions', p_transaction_id::text, p_action, p_old,
    COALESCE(p_new, '{}'::jsonb) || pg_catalog.jsonb_build_object(
      '_rpc', pg_catalog.jsonb_build_object('name', p_operation) || COALESCE(p_metadata, '{}'::jsonb)
    ),
    p_actor, 'db_rpc', 'user', pg_catalog.gen_random_uuid()
  );
END;
$$;

CREATE FUNCTION private.subsidy_purchase_result(
  p_operation text,
  p_transaction_id uuid,
  p_transaction_version integer,
  p_approval_status public.approval_status,
  p_items jsonb,
  p_noop boolean,
  p_old_receipt_url text,
  p_new_receipt_url text
)
RETURNS jsonb
LANGUAGE sql
IMMUTABLE
SECURITY INVOKER
SET search_path = ''
AS $$
  SELECT pg_catalog.jsonb_build_object(
    'schema_version', 1,
    'operation', p_operation,
    'transaction_id', p_transaction_id,
    'transaction_version', p_transaction_version,
    'approval_status', p_approval_status,
    'items', COALESCE(p_items, '[]'::jsonb),
    'noop', p_noop,
    'replayed', false,
    'old_receipt_url', p_old_receipt_url,
    'new_receipt_url', p_new_receipt_url
  );
$$;

-- The single combined transition approved -> receipt_received for one linked
-- item, run by decide_linked_purchase after the target purchase was approved
-- in the same transaction. Not reachable from any API role; the public
-- set_subsidy_status keeps refusing linked transitions until PR6.
CREATE FUNCTION private.confirm_linked_item_receipt(p_item_id uuid, p_partial_confirmed boolean)
RETURNS jsonb
LANGUAGE plpgsql
VOLATILE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_item public.subsidy_items%ROWTYPE;
  v_confirmed_count bigint;
  v_pending_count bigint;
  v_invalid_count bigint;
  v_confirmed_total bigint;
  v_version integer;
BEGIN
  SELECT si.* INTO v_item
  FROM public.subsidy_items AS si
  WHERE si.id = p_item_id
  FOR UPDATE;
  IF NOT FOUND OR v_item.deleted_at IS NOT NULL THEN
    RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
  END IF;
  IF private.subsidy_purchase_item_frozen(v_item.id, v_item.status, v_item.filing_locked) THEN
    RAISE EXCEPTION 'subsidy_purchase_locked' USING ERRCODE = '42501';
  END IF;
  IF v_item.ledger_mode IS DISTINCT FROM 'linked' OR v_item.status IS DISTINCT FROM 'approved' THEN
    RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
  END IF;

  SELECT
    count(*) FILTER (WHERE private.subsidy_purchase_is_confirmed(t.approval_status, t.approved_by, t.approved_at)),
    count(*) FILTER (WHERE t.approval_status = 'pending'),
    count(*) FILTER (
      WHERE t.approval_status <> 'rejected'
        AND NOT (
          private.subsidy_purchase_is_confirmed(t.approval_status, t.approved_by, t.approved_at)
          AND t.transaction_kind = 'expense'
          AND t.amount < 0
          AND NULLIF(pg_catalog.btrim(COALESCE(t.receipt_url, '')), '') IS NOT NULL
        )
    ),
    COALESCE(sum(l.allocated_amount::bigint) FILTER (
      WHERE private.subsidy_purchase_is_confirmed(t.approval_status, t.approved_by, t.approved_at)
    ), 0)
  INTO v_confirmed_count, v_pending_count, v_invalid_count, v_confirmed_total
  FROM public.subsidy_item_links AS l
  JOIN public.transactions AS t ON t.id = l.transaction_id
  WHERE l.subsidy_item_id = p_item_id
    AND l.role = 'purchase'
    AND t.deleted_at IS NULL;

  IF v_confirmed_count = 0 OR v_pending_count > 0 OR v_invalid_count > 0 THEN
    RAISE EXCEPTION 'subsidy_purchase_confirmation_incomplete' USING ERRCODE = '22023';
  END IF;
  IF v_confirmed_total < v_item.requested_amount AND p_partial_confirmed IS NOT TRUE THEN
    RAISE EXCEPTION 'subsidy_purchase_partial_confirmation_required' USING ERRCODE = '22023';
  END IF;

  -- Status and purchase revision change in one UPDATE: one version bump.
  UPDATE public.subsidy_items AS si
  SET status = 'receipt_received',
      purchase_revision = si.purchase_revision + 1,
      updated_at = pg_catalog.now()
  WHERE si.id = p_item_id
  RETURNING si.version INTO v_version;

  RETURN pg_catalog.jsonb_build_object(
    'subsidy_item_id', p_item_id,
    'partial_purchase_confirmed', COALESCE(p_partial_confirmed, false),
    'confirmed_total', v_confirmed_total,
    'requested_amount', v_item.requested_amount,
    'version', v_version
  );
END;
$$;

-- ---------------------------------------------------------------------------
-- 4 / 5.2 record_subsidy_purchase
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.record_subsidy_purchase(
  p_transaction_id uuid,
  p_purchase jsonb,
  p_allocations jsonb,
  p_expected_items jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_privileged boolean;
  v_purchase jsonb;
  v_allocations jsonb;
  v_expected jsonb;
  v_request jsonb;
  v_saved private.subsidy_purchase_requests%ROWTYPE;
  v_group uuid;
  v_date date;
  v_amount integer;
  v_receipt text;
  v_fiscal_year integer;
  v_wallet uuid;
  v_wallet_active boolean;
  v_wallet_default boolean;
  v_item_ids uuid[];
  v_inserted_id uuid;
  v_version integer;
  v_items jsonb;
  v_items_before jsonb;
  v_result jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    v_privileged := v_is_admin OR v_is_accounting;

    IF NOT private.subsidy_linked_ledger_enabled() THEN
      RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_purchase := private.subsidy_purchase_parse_purchase(p_purchase, true);
    IF p_purchase ? 'financial_account_id' AND NOT v_privileged THEN
      RAISE EXCEPTION 'subsidy_wallet_permission_denied' USING ERRCODE = '42501';
    END IF;
    v_allocations := private.subsidy_purchase_parse_allocations(p_allocations);
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
    v_request := pg_catalog.jsonb_build_object('purchase', v_purchase, 'allocations', v_allocations);

    v_group := (v_purchase ->> 'accounting_group_id')::uuid;
    v_date := (v_purchase ->> 'date')::date;
    v_amount := (v_purchase ->> 'amount')::integer;
    v_receipt := v_purchase ->> 'receipt_url';

    IF NOT public.is_receipt_path_owned_by_caller(v_receipt) THEN
      RAISE EXCEPTION 'subsidy_receipt_path_denied' USING ERRCODE = '42501';
    END IF;
    IF NOT public.can_file_into_group(v_group) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;

    -- A committed earlier attempt with the same UUID is replayed before any
    -- lock or expectation check.
    SELECT r.* INTO v_saved
    FROM private.subsidy_purchase_requests AS r
    WHERE r.transaction_id = p_transaction_id;
    IF NOT FOUND THEN
      v_fiscal_year := private.subsidy_purchase_fiscal_year(v_date);

      IF v_purchase ? 'financial_account_id' THEN
        v_wallet := (v_purchase ->> 'financial_account_id')::uuid;
      ELSE
        SELECT fa.id INTO v_wallet
        FROM public.financial_accounts AS fa
        WHERE fa.type = 'cash' AND fa.is_active
        ORDER BY fa.display_order ASC, fa.id ASC
        LIMIT 1;
      END IF;
      IF v_wallet IS NULL THEN
        RAISE EXCEPTION 'subsidy_wallet_invalid' USING ERRCODE = '22023';
      END IF;
      SELECT ws.is_active, ws.is_default_cash INTO v_wallet_active, v_wallet_default
      FROM private.transaction_wallet_guard_state(v_wallet) AS ws;
      IF v_wallet_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'subsidy_wallet_invalid' USING ERRCODE = '22023';
      END IF;
      IF NOT v_is_admin AND v_wallet_default IS DISTINCT FROM true
        AND NOT private.subsidy_purchase_year_is_current(v_fiscal_year)
      THEN
        RAISE EXCEPTION 'subsidy_wallet_permission_denied' USING ERRCODE = '42501';
      END IF;

      -- Reserve the UUID before any item lock. A concurrent creator with the
      -- same UUID makes this wait; its committed row then conflicts.
      INSERT INTO public.transactions (
        id, date, amount, description, accounting_group_id, fiscal_year_id,
        approval_status, receipt_url, created_by, remarks, financial_account_id,
        transaction_kind
      ) VALUES (
        p_transaction_id, v_date, -v_amount, v_purchase ->> 'description', v_group,
        v_fiscal_year, 'pending', v_receipt, v_actor, v_purchase ->> 'remarks',
        v_wallet, 'expense'
      )
      ON CONFLICT (id) DO NOTHING
      RETURNING id, version INTO v_inserted_id, v_version;

      IF v_inserted_id IS NULL THEN
        SELECT r.* INTO v_saved
        FROM private.subsidy_purchase_requests AS r
        WHERE r.transaction_id = p_transaction_id;
        IF NOT FOUND THEN
          RAISE EXCEPTION 'subsidy_purchase_idempotency_conflict' USING ERRCODE = '55000';
        END IF;
      END IF;
    END IF;

    IF v_saved.transaction_id IS NOT NULL THEN
      IF v_saved.actor_id IS DISTINCT FROM v_actor
        OR v_saved.request_payload IS DISTINCT FROM v_request
      THEN
        RAISE EXCEPTION 'subsidy_purchase_idempotency_conflict' USING ERRCODE = '55000';
      END IF;
      IF NOT EXISTS (
        SELECT 1 FROM public.transactions AS t
        WHERE t.id = p_transaction_id
          AND private.subsidy_purchase_tx_visible(t.created_by, t.accounting_group_id, t.deleted_at, v_actor, v_is_admin)
      ) THEN
        RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
      END IF;
      -- Reauthorize every endpoint the saved result reveals.
      IF NOT private.subsidy_purchase_items_visible(
        ARRAY(
          SELECT (entry.value ->> 'id')::uuid
          FROM pg_catalog.jsonb_array_elements(
            COALESCE(v_saved.result_payload -> 'items', '[]'::jsonb)) AS entry(value)
        ),
        v_actor, v_is_admin)
      THEN
        RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002';
      END IF;
      RETURN v_saved.result_payload || '{"replayed": true}'::jsonb;
    END IF;

    v_item_ids := private.subsidy_purchase_allocation_ids(v_allocations);
    PERFORM private.subsidy_purchase_lock_items(v_item_ids, v_actor, v_is_admin);

    IF NOT v_privileged AND EXISTS (
      SELECT 1 FROM public.subsidy_items AS si
      WHERE si.id = ANY (v_item_ids) AND si.applicant_id IS DISTINCT FROM v_actor
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_item_ids);
    PERFORM private.subsidy_purchase_assert_items_mutable(v_item_ids);
    PERFORM private.subsidy_purchase_assert_items_allocatable(v_item_ids, v_group);
    PERFORM private.subsidy_purchase_assert_items_year(v_item_ids, v_is_admin);
    IF private.subsidy_purchase_allocation_total(v_allocations) > v_amount::bigint THEN
      RAISE EXCEPTION 'subsidy_purchase_allocation_exceeded' USING ERRCODE = '22023';
    END IF;

    v_items_before := private.subsidy_purchase_item_states(v_item_ids);
    PERFORM private.subsidy_purchase_apply_allocations(p_transaction_id, '[]'::jsonb, v_allocations, v_actor);
    v_items := private.subsidy_purchase_bump_items(v_item_ids);

    PERFORM private.subsidy_purchase_audit(
      'record_subsidy_purchase', p_transaction_id, 'INSERT', v_actor,
      NULL,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', 'pending',
        'amount', -v_amount,
        'receipt_url', v_receipt,
        'allocations', v_allocations
      ),
      pg_catalog.jsonb_build_object(
        'reason', NULL,
        'affected_item_ids', pg_catalog.to_jsonb(v_item_ids),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    v_result := private.subsidy_purchase_result(
      'record_subsidy_purchase', p_transaction_id, v_version, 'pending',
      v_items, false, NULL, v_receipt
    );
    INSERT INTO private.subsidy_purchase_requests (
      transaction_id, actor_id, request_payload, result_payload
    ) VALUES (p_transaction_id, v_actor, v_request, v_result);

    RETURN v_result;
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5.3 link_existing_subsidy_purchase
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.link_existing_subsidy_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_allocations jsonb,
  p_expected_items jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_allocations jsonb;
  v_expected jsonb;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_union uuid[];
  v_changed uuid[];
  v_version integer;
  v_items jsonb;
  v_items_before jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    IF NOT (v_is_admin OR v_is_accounting) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF NOT private.subsidy_linked_ledger_enabled() THEN
      RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
    END IF;
    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_allocations := private.subsidy_purchase_parse_allocations(p_allocations);
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);

    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.fiscal_year_id IS NULL
      OR NOT EXISTS (SELECT 1 FROM public.fiscal_years AS fy WHERE fy.year = v_tx.fiscal_year_id)
    THEN
      RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
    END IF;
    IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id) THEN
      RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;

    IF v_tx.transaction_kind IS DISTINCT FROM 'expense' OR v_tx.amount >= 0
      OR v_tx.transfer_id IS NOT NULL OR v_tx.subsidy_item_id IS NOT NULL
      OR EXISTS (
        SELECT 1 FROM public.subsidy_item_links AS l
        WHERE l.transaction_id = v_tx.id AND l.role = 'grant'
      )
      OR NOT (
        v_tx.approval_status = 'pending'
        OR private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at)
      )
    THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    IF NULLIF(pg_catalog.btrim(COALESCE(v_tx.receipt_url, '')), '') IS NULL THEN
      RAISE EXCEPTION 'subsidy_receipt_required' USING ERRCODE = '22023';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    v_union := ARRAY(
      SELECT DISTINCT ids.id
      FROM pg_catalog.unnest(
        private.subsidy_purchase_allocation_ids(v_current)
        || private.subsidy_purchase_allocation_ids(v_allocations)
      ) AS ids(id)
      ORDER BY ids.id
    );
    PERFORM private.subsidy_purchase_lock_items(v_union, v_actor, v_is_admin);
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_union);

    v_changed := private.subsidy_purchase_changed_item_ids(v_current, v_allocations);
    IF pg_catalog.cardinality(v_changed) = 0 THEN
      RETURN private.subsidy_purchase_result(
        'link_existing_subsidy_purchase', v_tx.id, v_tx.version, v_tx.approval_status,
        private.subsidy_purchase_item_states(v_union), true, v_tx.receipt_url, v_tx.receipt_url
      );
    END IF;

    -- Q1=A: a refunded purchase that is already linked is never changed in
    -- place; only its first attachment is allowed.
    IF v_tx.approval_status = 'refunded' AND v_current <> '[]'::jsonb THEN
      RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
    END IF;
    PERFORM private.subsidy_purchase_assert_items_mutable(v_union);
    PERFORM private.subsidy_purchase_assert_items_allocatable(v_changed, v_tx.accounting_group_id);
    PERFORM private.subsidy_purchase_assert_items_year(v_changed, v_is_admin);
    IF private.subsidy_purchase_allocation_total(v_allocations) > pg_catalog.abs(v_tx.amount::bigint) THEN
      RAISE EXCEPTION 'subsidy_purchase_allocation_exceeded' USING ERRCODE = '22023';
    END IF;

    v_items_before := private.subsidy_purchase_item_states(v_union);
    PERFORM private.subsidy_purchase_apply_allocations(v_tx.id, v_current, v_allocations, v_actor);

    -- Content, wallet, creator and approval are preserved; only the purchase
    -- revision moves, giving exactly one version bump.
    UPDATE public.transactions AS t
    SET subsidy_purchase_revision = t.subsidy_purchase_revision + 1,
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version INTO v_version;

    PERFORM private.subsidy_purchase_bump_items(v_changed);
    v_items := private.subsidy_purchase_item_states(v_union);

    PERFORM private.subsidy_purchase_audit(
      'link_existing_subsidy_purchase', v_tx.id, 'UPDATE', v_actor,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_tx.version,
        'approval_status', v_tx.approval_status,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', v_tx.approval_status,
        'allocations', v_allocations
      ),
      pg_catalog.jsonb_build_object(
        'reason', NULL,
        'approval_preserved', v_tx.approval_status <> 'pending',
        'affected_item_ids', pg_catalog.to_jsonb(v_changed),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    RETURN private.subsidy_purchase_result(
      'link_existing_subsidy_purchase', v_tx.id, v_version, v_tx.approval_status,
      v_items, false, v_tx.receipt_url, v_tx.receipt_url
    );
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5.4 update_linked_purchase
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.update_linked_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_changes jsonb,
  p_allocations jsonb,
  p_expected_items jsonb,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_privileged boolean;
  v_changes jsonb;
  v_allocations jsonb;
  v_expected jsonb;
  v_reason text;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_union uuid[];
  v_changed uuid[];
  v_added uuid[];
  v_affected uuid[];
  v_new_date date;
  v_new_fiscal_year integer;
  v_new_amount integer;
  v_new_description text;
  v_new_receipt text;
  v_new_remarks text;
  v_new_wallet uuid;
  v_wallet_active boolean;
  v_content_changed boolean;
  v_confirmed boolean;
  v_reset boolean;
  v_version integer;
  v_status public.approval_status;
  v_items jsonb;
  v_items_before jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    v_privileged := v_is_admin OR v_is_accounting;

    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_changes := private.subsidy_purchase_parse_purchase(p_changes, false);
    IF p_changes ? 'financial_account_id' AND NOT v_privileged THEN
      RAISE EXCEPTION 'subsidy_wallet_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF p_allocations IS NOT NULL AND pg_catalog.jsonb_typeof(p_allocations) <> 'null' THEN
      v_allocations := private.subsidy_purchase_parse_allocations(p_allocations);
    END IF;
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
    v_reason := private.subsidy_purchase_parse_reason(p_reason);

    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) OR NOT EXISTS (
      SELECT 1 FROM public.subsidy_item_links AS l
      WHERE l.transaction_id = v_tx.id AND l.role = 'purchase'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT v_privileged AND (
      v_tx.created_by IS DISTINCT FROM v_actor OR v_tx.approval_status <> 'pending'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.fiscal_year_id IS NULL THEN
      RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
    END IF;
    IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id) THEN
      RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    v_allocations := COALESCE(v_allocations, v_current);
    v_union := ARRAY(
      SELECT DISTINCT ids.id
      FROM pg_catalog.unnest(
        private.subsidy_purchase_allocation_ids(v_current)
        || private.subsidy_purchase_allocation_ids(v_allocations)
      ) AS ids(id)
      ORDER BY ids.id
    );
    PERFORM private.subsidy_purchase_lock_items(v_union, v_actor, v_is_admin);
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_union);

    v_new_date := COALESCE((v_changes ->> 'date')::date, v_tx.date);
    v_new_amount := CASE WHEN v_changes ? 'amount'
      THEN -((v_changes ->> 'amount')::integer) ELSE v_tx.amount END;
    v_new_description := COALESCE(v_changes ->> 'description', v_tx.description);
    v_new_receipt := COALESCE(v_changes ->> 'receipt_url', v_tx.receipt_url);
    v_new_remarks := CASE WHEN v_changes ? 'remarks' THEN v_changes ->> 'remarks' ELSE v_tx.remarks END;
    v_new_wallet := COALESCE((v_changes ->> 'financial_account_id')::uuid, v_tx.financial_account_id);

    v_content_changed :=
      ROW(v_new_date, v_new_amount, v_new_description, v_new_receipt, v_new_remarks, v_new_wallet)
      IS DISTINCT FROM
      ROW(v_tx.date, v_tx.amount, v_tx.description, v_tx.receipt_url, v_tx.remarks, v_tx.financial_account_id);
    v_changed := private.subsidy_purchase_changed_item_ids(v_current, v_allocations);

    IF NOT v_content_changed AND pg_catalog.cardinality(v_changed) = 0 THEN
      RETURN private.subsidy_purchase_result(
        'update_linked_purchase', v_tx.id, v_tx.version, v_tx.approval_status,
        private.subsidy_purchase_item_states(v_union), true, v_tx.receipt_url, v_tx.receipt_url
      );
    END IF;

    -- Q1 = A: refunded purchases are corrected by separate transactions.
    IF v_tx.approval_status = 'refunded' THEN
      RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
    END IF;
    v_confirmed := private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at);
    -- Q3 = B: rejected rows stay history; other unconfirmed states are invalid.
    IF v_tx.approval_status <> 'pending' AND NOT v_confirmed THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    v_reset := v_confirmed;
    IF v_reset AND v_reason IS NULL THEN
      RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023';
    END IF;

    PERFORM private.subsidy_purchase_assert_items_mutable(v_union);
    IF pg_catalog.cardinality(v_changed) > 0 THEN
      PERFORM private.subsidy_purchase_assert_items_allocatable(v_changed, v_tx.accounting_group_id);
      v_added := ARRAY(
        SELECT ids.id FROM pg_catalog.unnest(private.subsidy_purchase_allocation_ids(v_allocations)) AS ids(id)
        EXCEPT
        SELECT ids.id FROM pg_catalog.unnest(private.subsidy_purchase_allocation_ids(v_current)) AS ids(id)
      );
      IF pg_catalog.cardinality(v_added) > 0 AND NOT private.subsidy_linked_ledger_enabled() THEN
        RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
      END IF;
      IF NOT v_privileged AND EXISTS (
        SELECT 1 FROM public.subsidy_items AS si
        WHERE si.id = ANY (v_union) AND si.applicant_id IS DISTINCT FROM v_actor
      ) THEN
        RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
      END IF;
    END IF;

    v_affected := CASE WHEN v_content_changed OR v_reset THEN v_union ELSE v_changed END;
    PERFORM private.subsidy_purchase_assert_items_year(v_affected, v_is_admin);

    v_new_fiscal_year := v_tx.fiscal_year_id;
    IF v_new_date IS DISTINCT FROM v_tx.date THEN
      v_new_fiscal_year := private.subsidy_purchase_fiscal_year(v_new_date);
      IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_new_fiscal_year) THEN
        RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
      END IF;
    END IF;

    IF private.subsidy_purchase_allocation_total(v_allocations) > pg_catalog.abs(v_new_amount::bigint) THEN
      RAISE EXCEPTION 'subsidy_purchase_allocation_exceeded' USING ERRCODE = '22023';
    END IF;

    IF v_new_receipt IS DISTINCT FROM v_tx.receipt_url
      AND NOT public.is_receipt_path_owned_by_caller(v_new_receipt)
    THEN
      RAISE EXCEPTION 'subsidy_receipt_path_denied' USING ERRCODE = '42501';
    END IF;

    IF v_new_wallet IS DISTINCT FROM v_tx.financial_account_id THEN
      SELECT ws.is_active INTO v_wallet_active
      FROM private.transaction_wallet_guard_state(v_new_wallet) AS ws;
      IF v_wallet_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'subsidy_wallet_invalid' USING ERRCODE = '22023';
      END IF;
    END IF;

    v_items_before := private.subsidy_purchase_item_states(v_union);
    IF pg_catalog.cardinality(v_changed) > 0 THEN
      PERFORM private.subsidy_purchase_apply_allocations(v_tx.id, v_current, v_allocations, v_actor);
    END IF;

    -- Content, approval reset and allocation revision in one UPDATE: one
    -- version bump.
    UPDATE public.transactions AS t
    SET date = v_new_date,
        fiscal_year_id = v_new_fiscal_year,
        amount = v_new_amount,
        description = v_new_description,
        receipt_url = v_new_receipt,
        remarks = v_new_remarks,
        financial_account_id = v_new_wallet,
        approval_status = CASE WHEN v_reset THEN 'pending'::public.approval_status ELSE t.approval_status END,
        approved_by = CASE WHEN v_reset THEN NULL ELSE t.approved_by END,
        approved_at = CASE WHEN v_reset THEN NULL ELSE t.approved_at END,
        rejected_reason = CASE WHEN v_reset THEN NULL ELSE t.rejected_reason END,
        subsidy_purchase_revision = t.subsidy_purchase_revision
          + CASE WHEN pg_catalog.cardinality(v_changed) > 0 THEN 1 ELSE 0 END,
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version, t.approval_status INTO v_version, v_status;

    PERFORM private.subsidy_purchase_bump_items(v_affected);
    v_items := private.subsidy_purchase_item_states(v_union);

    PERFORM private.subsidy_purchase_audit(
      'update_linked_purchase', v_tx.id, 'UPDATE', v_actor,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_tx.version,
        'approval_status', v_tx.approval_status,
        'date', v_tx.date,
        'amount', v_tx.amount,
        'description', v_tx.description,
        'receipt_url', v_tx.receipt_url,
        'remarks', v_tx.remarks,
        'financial_account_id', v_tx.financial_account_id,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', v_status,
        'date', v_new_date,
        'amount', v_new_amount,
        'description', v_new_description,
        'receipt_url', v_new_receipt,
        'remarks', v_new_remarks,
        'financial_account_id', v_new_wallet,
        'allocations', v_allocations
      ),
      pg_catalog.jsonb_build_object(
        'reason', v_reason,
        'reapproval_required', v_reset,
        'affected_item_ids', pg_catalog.to_jsonb(v_affected),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    RETURN private.subsidy_purchase_result(
      'update_linked_purchase', v_tx.id, v_version, v_status,
      v_items, false, v_tx.receipt_url, v_new_receipt
    );
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5.5 delete_linked_purchase (soft delete; links and receipt are history)
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.delete_linked_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_privileged boolean;
  v_expected jsonb;
  v_reason text;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_ids uuid[];
  v_version integer;
  v_items jsonb;
  v_items_before jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    v_privileged := v_is_admin OR v_is_accounting;

    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
    v_reason := private.subsidy_purchase_parse_reason(p_reason);

    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) OR NOT EXISTS (
      SELECT 1 FROM public.subsidy_item_links AS l
      WHERE l.transaction_id = v_tx.id AND l.role = 'purchase'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT v_privileged AND (
      v_tx.created_by IS DISTINCT FROM v_actor OR v_tx.approval_status <> 'pending'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.fiscal_year_id IS NULL THEN
      RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
    END IF;
    IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id) THEN
      RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;

    -- Q1 = A: no in-place deletion of a reimbursed purchase.
    IF v_tx.approval_status = 'refunded' THEN
      RAISE EXCEPTION 'subsidy_transition_consult_required' USING ERRCODE = '42501';
    END IF;
    IF NOT (
      v_tx.approval_status IN ('pending', 'rejected')
      OR private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at)
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;
    IF private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at)
      AND v_reason IS NULL
    THEN
      RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    v_ids := private.subsidy_purchase_allocation_ids(v_current);
    PERFORM private.subsidy_purchase_lock_items(v_ids, v_actor, v_is_admin);
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_ids);
    PERFORM private.subsidy_purchase_assert_items_mutable(v_ids);
    PERFORM private.subsidy_purchase_assert_items_year(v_ids, v_is_admin);

    v_items_before := private.subsidy_purchase_item_states(v_ids);
    UPDATE public.transactions AS t
    SET deleted_at = pg_catalog.now(),
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version INTO v_version;
    v_items := private.subsidy_purchase_bump_items(v_ids);

    PERFORM private.subsidy_purchase_audit(
      'delete_linked_purchase', v_tx.id, 'SOFT_DELETE', v_actor,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_tx.version,
        'approval_status', v_tx.approval_status,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', v_tx.approval_status,
        'allocations', v_current,
        'links_preserved', true
      ),
      pg_catalog.jsonb_build_object(
        'reason', v_reason,
        'affected_item_ids', pg_catalog.to_jsonb(v_ids),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    RETURN private.subsidy_purchase_result(
      'delete_linked_purchase', v_tx.id, v_version, v_tx.approval_status,
      v_items, false, v_tx.receipt_url, v_tx.receipt_url
    );
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$$;

-- ---------------------------------------------------------------------------
-- 5.6 decide_linked_purchase
-- ---------------------------------------------------------------------------

CREATE FUNCTION public.decide_linked_purchase(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_decision text,
  p_financial_account_id uuid,
  p_receipt_confirmations jsonb,
  p_expected_items jsonb,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_is_accounting boolean;
  v_confirmations jsonb;
  v_expected jsonb;
  v_reason text;
  v_tx public.transactions%ROWTYPE;
  v_current jsonb;
  v_ids uuid[];
  v_selected uuid[];
  v_wallet uuid;
  v_wallet_active boolean;
  v_target public.approval_status;
  v_version integer;
  v_confirmation jsonb;
  v_confirmed_items jsonb := '[]'::jsonb;
  v_items jsonb;
  v_items_before jsonb;
BEGIN
  BEGIN
    SELECT actor.actor_id, actor.is_admin, actor.is_accounting
    INTO v_actor, v_is_admin, v_is_accounting
    FROM private.subsidy_purchase_actor() AS actor;
    IF NOT (v_is_admin OR v_is_accounting) THEN
      RAISE EXCEPTION 'subsidy_purchase_permission_denied' USING ERRCODE = '42501';
    END IF;

    IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0
      OR p_decision IS NULL OR p_decision NOT IN ('approve', 'reject', 'refund')
    THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    v_confirmations := private.subsidy_purchase_parse_confirmations(p_receipt_confirmations);
    v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
    v_reason := private.subsidy_purchase_parse_reason(p_reason);
    IF p_decision <> 'approve' AND (
      p_financial_account_id IS NOT NULL OR pg_catalog.jsonb_array_length(v_confirmations) > 0
    ) THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
    IF p_decision = 'reject' AND v_reason IS NULL THEN
      RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023';
    END IF;

    SELECT t.* INTO v_tx
    FROM public.transactions AS t
    WHERE t.id = p_transaction_id
    FOR UPDATE;
    IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
      v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin
    ) OR NOT EXISTS (
      SELECT 1 FROM public.subsidy_item_links AS l
      WHERE l.transaction_id = v_tx.id AND l.role = 'purchase'
    ) THEN
      RAISE EXCEPTION 'subsidy_purchase_not_found' USING ERRCODE = 'P0002';
    END IF;
    IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
      RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.fiscal_year_id IS NULL THEN
      RAISE EXCEPTION 'subsidy_purchase_fiscal_year_invalid' USING ERRCODE = '22023';
    END IF;
    IF NOT v_is_admin AND NOT private.subsidy_purchase_year_is_current(v_tx.fiscal_year_id) THEN
      RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
    END IF;
    IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    -- Nobody decides their own purchase, admin included.
    IF v_tx.created_by IS NOT DISTINCT FROM v_actor THEN
      RAISE EXCEPTION 'subsidy_purchase_self_decision_denied' USING ERRCODE = '42501';
    END IF;

    v_target := CASE p_decision
      WHEN 'approve' THEN 'approved'::public.approval_status
      WHEN 'reject' THEN 'rejected'::public.approval_status
      ELSE 'refunded'::public.approval_status
    END;
    IF (p_decision IN ('approve', 'reject') AND v_tx.approval_status <> 'pending')
      OR (p_decision = 'refund' AND v_tx.approval_status <> 'approved')
    THEN
      RAISE EXCEPTION 'subsidy_purchase_state_invalid' USING ERRCODE = '22023';
    END IF;

    v_current := private.subsidy_purchase_current_allocations(v_tx.id);
    v_ids := private.subsidy_purchase_allocation_ids(v_current);
    PERFORM private.subsidy_purchase_lock_items(v_ids, v_actor, v_is_admin);
    IF private.subsidy_purchase_current_allocations(v_tx.id) IS DISTINCT FROM v_current THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    END IF;
    PERFORM private.subsidy_purchase_check_expected(v_expected, v_ids);

    v_selected := ARRAY(
      SELECT (rows.value ->> 'subsidy_item_id')::uuid
      FROM pg_catalog.jsonb_array_elements(v_confirmations) AS rows(value)
      ORDER BY (rows.value ->> 'subsidy_item_id')::uuid
    );
    IF NOT (v_selected <@ v_ids) THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    -- Reimbursement stays possible after submission / filing lock (PR4 T7).
    IF p_decision <> 'refund' THEN
      PERFORM private.subsidy_purchase_assert_items_mutable(v_ids);
    END IF;
    PERFORM private.subsidy_purchase_assert_items_year(v_ids, v_is_admin);

    IF p_decision = 'approve' THEN
      v_wallet := COALESCE(p_financial_account_id, v_tx.financial_account_id);
      SELECT ws.is_active INTO v_wallet_active
      FROM private.transaction_wallet_guard_state(v_wallet) AS ws;
      IF v_wallet_active IS DISTINCT FROM true THEN
        RAISE EXCEPTION 'subsidy_wallet_invalid' USING ERRCODE = '22023';
      END IF;
    ELSE
      v_wallet := v_tx.financial_account_id;
    END IF;

    v_items_before := private.subsidy_purchase_item_states(v_ids);
    UPDATE public.transactions AS t
    SET approval_status = v_target,
        approved_by = CASE WHEN p_decision = 'refund' THEN t.approved_by ELSE v_actor END,
        approved_at = CASE WHEN p_decision = 'refund' THEN t.approved_at ELSE pg_catalog.now() END,
        rejected_reason = CASE WHEN p_decision = 'reject' THEN v_reason
                               WHEN p_decision = 'approve' THEN NULL
                               ELSE t.rejected_reason END,
        financial_account_id = v_wallet,
        updated_at = pg_catalog.now()
    WHERE t.id = v_tx.id
    RETURNING t.version INTO v_version;

    -- Combined receipt confirmation: every precondition is evaluated after the
    -- approval above; any failure rolls back the approval and every item.
    FOR v_confirmation IN
      SELECT rows.value FROM pg_catalog.jsonb_array_elements(v_confirmations) AS rows(value)
      ORDER BY (rows.value ->> 'subsidy_item_id')::uuid
    LOOP
      v_confirmed_items := v_confirmed_items || pg_catalog.jsonb_build_array(
        private.confirm_linked_item_receipt(
          (v_confirmation ->> 'subsidy_item_id')::uuid,
          (v_confirmation ->> 'partial_purchase_confirmed')::boolean
        )
      );
    END LOOP;

    PERFORM private.subsidy_purchase_bump_items(ARRAY(
      SELECT ids.id FROM pg_catalog.unnest(v_ids) AS ids(id)
      EXCEPT
      SELECT ids.id FROM pg_catalog.unnest(v_selected) AS ids(id)
    ));
    v_items := private.subsidy_purchase_item_states(v_ids);

    PERFORM private.subsidy_purchase_audit(
      'decide_linked_purchase', v_tx.id, 'UPDATE', v_actor,
      pg_catalog.jsonb_build_object(
        'transaction_version', v_tx.version,
        'approval_status', v_tx.approval_status,
        'financial_account_id', v_tx.financial_account_id,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'transaction_version', v_version,
        'approval_status', v_target,
        'financial_account_id', v_wallet,
        'allocations', v_current
      ),
      pg_catalog.jsonb_build_object(
        'reason', v_reason,
        'decision', p_decision,
        'receipt_confirmations', v_confirmed_items,
        'affected_item_ids', pg_catalog.to_jsonb(v_ids),
        'items_before', v_items_before,
        'items_after', v_items
      )
    );

    RETURN private.subsidy_purchase_result(
      'decide_linked_purchase', v_tx.id, v_version, v_target,
      v_items, false, v_tx.receipt_url, v_tx.receipt_url
    );
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_purchase_conflict' USING ERRCODE = '55000';
    WHEN invalid_text_representation OR numeric_value_out_of_range
      OR invalid_datetime_format OR datetime_field_overflow
      OR string_data_right_truncation THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
END;
$$;

-- ---------------------------------------------------------------------------
-- Ownership and privileges
-- ---------------------------------------------------------------------------

DO $acl$
DECLARE
  v_function regprocedure;
BEGIN
  FOR v_function IN
    SELECT p.oid::regprocedure
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'private'
      AND (p.proname LIKE 'subsidy_purchase\_%' OR p.proname = 'confirm_linked_item_receipt')
  LOOP
    EXECUTE pg_catalog.format('ALTER FUNCTION %s OWNER TO postgres', v_function);
    EXECUTE pg_catalog.format(
      'REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role', v_function);
  END LOOP;

  FOR v_function IN
    SELECT p.oid::regprocedure
    FROM pg_catalog.pg_proc AS p
    JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.proname IN ('record_subsidy_purchase', 'link_existing_subsidy_purchase',
                        'update_linked_purchase', 'delete_linked_purchase',
                        'decide_linked_purchase')
  LOOP
    EXECUTE pg_catalog.format('ALTER FUNCTION %s OWNER TO postgres', v_function);
    EXECUTE pg_catalog.format(
      'REVOKE ALL ON FUNCTION %s FROM PUBLIC, anon, authenticated, service_role', v_function);
    EXECUTE pg_catalog.format('GRANT EXECUTE ON FUNCTION %s TO authenticated', v_function);
  END LOOP;
END;
$acl$;

DO $assert$
BEGIN
  IF EXISTS (
    SELECT 1 FROM public.system_config AS sc
    WHERE sc.key = 'subsidy_linked_ledger_enabled' AND sc.value IS DISTINCT FROM 'false'
  ) THEN
    RAISE EXCEPTION 'PR5a must not run with the linked ledger flag enabled';
  END IF;
END;
$assert$;

COMMIT;
