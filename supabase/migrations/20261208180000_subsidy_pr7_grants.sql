-- PR7 stage 7a: real subsidy grant income, installments and explicit completion.
-- The linked-ledger feature flag remains untouched and disabled by default.
BEGIN;

-- ---------------------------------------------------------------------------
-- Item revision and freeze invariants
-- ---------------------------------------------------------------------------
ALTER TABLE public.subsidy_items
  ADD COLUMN grant_revision integer NOT NULL DEFAULT 0
    CONSTRAINT subsidy_items_grant_revision_check CHECK (grant_revision >= 0);

COMMENT ON COLUMN public.subsidy_items.grant_revision IS
  'Database-managed optimistic revision for grant changes visible to a linked subsidy item.';

CREATE FUNCTION private.guard_subsidy_items_grant_revision()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF NEW.grant_revision IS DISTINCT FROM 0 THEN
      RAISE EXCEPTION 'subsidy_grant_rpc_required' USING ERRCODE = '42501';
    END IF;
    RETURN NEW;
  END IF;
  IF NEW.grant_revision IS DISTINCT FROM OLD.grant_revision
    AND current_user IN ('authenticated', 'anon', 'service_role')
  THEN
    RAISE EXCEPTION 'subsidy_grant_rpc_required' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION private.guard_subsidy_items_grant_revision() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_grant_revision()
  FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER guard_subsidy_items_grant_revision
  BEFORE INSERT OR UPDATE ON public.subsidy_items
  FOR EACH ROW EXECUTE FUNCTION private.guard_subsidy_items_grant_revision();

-- Keep the PR6c complete-row freeze comparison, allowing only this database
-- metadata column in addition to the existing status/revision metadata.
CREATE OR REPLACE FUNCTION private.guard_subsidy_items_filing_freeze()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = ''
AS $$
BEGIN
  IF OLD.filing_locked
    AND (pg_catalog.to_jsonb(NEW) - ARRAY['status', 'remarks', 'version',
           'purchase_revision', 'grant_revision', 'updated_at', 'filing_locked'])
      IS DISTINCT FROM
        (pg_catalog.to_jsonb(OLD) - ARRAY['status', 'remarks', 'version',
           'purchase_revision', 'grant_revision', 'updated_at', 'filing_locked'])
  THEN
    RAISE EXCEPTION 'subsidy_item_filing_locked' USING ERRCODE = '42501';
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION private.guard_subsidy_items_filing_freeze() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_subsidy_items_filing_freeze()
  FROM PUBLIC, anon, authenticated, service_role;

-- Once a grant is received, trusted application paths may only invalidate its
-- approval state under Q1=A. Its financial identity and evidence stay fixed.
CREATE FUNCTION private.subsidy_grant_has_link(p_transaction_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.subsidy_item_links l
    WHERE l.transaction_id = p_transaction_id AND l.role = 'grant');
$$;
ALTER FUNCTION private.subsidy_grant_has_link(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_grant_has_link(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.subsidy_grant_is_received(p_transaction_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT EXISTS (SELECT 1 FROM public.transactions t
    WHERE t.id = p_transaction_id AND t.approval_status = 'received')
    AND private.subsidy_grant_has_link(p_transaction_id);
$$;
ALTER FUNCTION private.subsidy_grant_is_received(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_grant_is_received(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.guard_received_subsidy_grant()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_has_grant boolean;
BEGIN
  IF TG_OP = 'DELETE' THEN
    IF private.subsidy_grant_has_link(OLD.id)
      AND OLD.approval_status = 'received'
    THEN
      RAISE EXCEPTION 'subsidy_grant_received_immutable' USING ERRCODE = '42501';
    END IF;
    RETURN OLD;
  END IF;
  v_has_grant := private.subsidy_grant_has_link(OLD.id);
  IF v_has_grant AND OLD.approval_status = 'received' THEN
    IF ROW(NEW.amount, NEW.transaction_kind, NEW.date, NEW.fiscal_year_id,
           NEW.accounting_group_id, NEW.financial_account_id, NEW.description,
           NEW.receipt_url, NEW.subsidy_item_id, NEW.transfer_id,
           NEW.created_by, NEW.deleted_at)
       IS DISTINCT FROM
       ROW(OLD.amount, OLD.transaction_kind, OLD.date, OLD.fiscal_year_id,
           OLD.accounting_group_id, OLD.financial_account_id, OLD.description,
           OLD.receipt_url, OLD.subsidy_item_id, OLD.transfer_id,
           OLD.created_by, OLD.deleted_at)
    THEN
      RAISE EXCEPTION 'subsidy_grant_received_immutable' USING ERRCODE = '42501';
    END IF;
    IF ROW(NEW.approval_status, NEW.approved_by, NEW.approved_at, NEW.rejected_reason)
       IS DISTINCT FROM
       ROW(OLD.approval_status, OLD.approved_by, OLD.approved_at, OLD.rejected_reason)
      AND NOT (NEW.approval_status = 'rejected' AND NEW.approved_by IS NULL
        AND NEW.approved_at IS NULL AND NULLIF(pg_catalog.btrim(NEW.rejected_reason), '') IS NOT NULL
        AND auth.role() = 'authenticated' AND auth.uid() IS NOT NULL AND public.is_admin())
    THEN
      RAISE EXCEPTION 'subsidy_grant_received_immutable' USING ERRCODE = '42501';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION private.guard_received_subsidy_grant() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_received_subsidy_grant()
  FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER guard_received_subsidy_grant
  BEFORE UPDATE OR DELETE ON public.transactions
  FOR EACH ROW EXECUTE FUNCTION private.guard_received_subsidy_grant();

CREATE FUNCTION private.guard_received_subsidy_grant_link()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
BEGIN
  IF TG_OP = 'DELETE' AND private.subsidy_grant_is_received(OLD.transaction_id) THEN
    RAISE EXCEPTION 'subsidy_grant_received_immutable' USING ERRCODE = '42501';
  ELSIF TG_OP = 'UPDATE' AND (
    private.subsidy_grant_is_received(OLD.transaction_id)
    OR private.subsidy_grant_is_received(NEW.transaction_id)
  ) THEN
    RAISE EXCEPTION 'subsidy_grant_received_immutable' USING ERRCODE = '42501';
  ELSIF TG_OP = 'INSERT' AND private.subsidy_grant_is_received(NEW.transaction_id) THEN
    RAISE EXCEPTION 'subsidy_grant_received_immutable' USING ERRCODE = '42501';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;
ALTER FUNCTION private.guard_received_subsidy_grant_link() OWNER TO postgres;
REVOKE ALL ON FUNCTION private.guard_received_subsidy_grant_link()
  FROM PUBLIC, anon, authenticated, service_role;
CREATE TRIGGER guard_received_subsidy_grant_link
  BEFORE UPDATE OR DELETE ON public.subsidy_item_links
  FOR EACH ROW EXECUTE FUNCTION private.guard_received_subsidy_grant_link();

-- Private request table: a successful create is the only reservation record.
CREATE TABLE private.subsidy_grant_requests (
  transaction_id uuid PRIMARY KEY,
  actor_id uuid NOT NULL,
  request_payload jsonb NOT NULL,
  result_payload jsonb NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE private.subsidy_grant_requests OWNER TO postgres;
REVOKE ALL ON TABLE private.subsidy_grant_requests
  FROM PUBLIC, anon, authenticated, service_role;
COMMENT ON TABLE private.subsidy_grant_requests IS
  'Successful create_subsidy_grant request payloads and original results for same-UUID idempotent replay.';

-- ---------------------------------------------------------------------------
-- Private grant helpers
-- ---------------------------------------------------------------------------
CREATE FUNCTION private.subsidy_grant_actor(p_admin_only boolean DEFAULT false)
RETURNS TABLE (actor_id uuid, is_admin boolean, is_accounting boolean)
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid := auth.uid();
  v_admin boolean;
  v_accounting boolean;
BEGIN
  IF v_actor IS NULL OR auth.role() IS DISTINCT FROM 'authenticated' THEN
    RAISE EXCEPTION 'subsidy_auth_required' USING ERRCODE = '42501';
  END IF;
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'subsidy_password_change_required' USING ERRCODE = '42501';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.profiles p WHERE p.id = v_actor AND p.deleted_at IS NULL)
    OR public.is_tier7()
  THEN
    RAISE EXCEPTION 'subsidy_grant_permission_denied' USING ERRCODE = '42501';
  END IF;
  v_admin := public.is_admin();
  v_accounting := public.has_role('会計');
  IF NOT (v_admin OR v_accounting) OR (p_admin_only AND NOT v_admin) THEN
    RAISE EXCEPTION 'subsidy_grant_permission_denied' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY SELECT v_actor, v_admin, v_accounting;
END;
$$;

CREATE FUNCTION private.subsidy_grant_parse_allocations(p_input jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_row jsonb;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'array'
     OR pg_catalog.jsonb_array_length(p_input) = 0 OR pg_catalog.jsonb_array_length(p_input) > 100
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  FOR v_row IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_input) e(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_row) IS DISTINCT FROM 'object'
      OR (SELECT pg_catalog.array_agg(k.key ORDER BY k.key)
          FROM pg_catalog.jsonb_object_keys(v_row) k(key))
         IS DISTINCT FROM ARRAY['allocated_amount', 'subsidy_item_id']
      OR NOT private.subsidy_purchase_is_uuid(v_row -> 'subsidy_item_id')
      OR NOT private.subsidy_purchase_is_yen(v_row -> 'allocated_amount', false)
    THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
    v_rows := v_rows || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'subsidy_item_id', (v_row ->> 'subsidy_item_id')::uuid,
      'allocated_amount', (v_row ->> 'allocated_amount')::integer));
  END LOOP;
  IF (SELECT count(DISTINCT x.value ->> 'subsidy_item_id')
      FROM pg_catalog.jsonb_array_elements(v_rows) x(value)) <> pg_catalog.jsonb_array_length(v_rows)
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  RETURN (SELECT pg_catalog.jsonb_agg(x.value ORDER BY (x.value ->> 'subsidy_item_id')::uuid)
          FROM pg_catalog.jsonb_array_elements(v_rows) x(value));
END;
$$;

CREATE FUNCTION private.subsidy_grant_parse_input(p_input jsonb)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_key text;
  v_date text;
  v_description text;
  v_receipt text;
  v_remarks text;
  v_reason text;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'object'
    OR NOT (p_input ?& ARRAY['date','amount','accounting_group_id','financial_account_id','description'])
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  IF p_input -> 'financial_account_id' = 'null'::jsonb THEN
    RAISE EXCEPTION 'subsidy_grant_wallet_required' USING ERRCODE = '22023';
  END IF;
  FOR v_key IN SELECT k.key FROM pg_catalog.jsonb_object_keys(p_input) k(key)
  LOOP
    IF NOT (v_key = ANY (ARRAY['date','amount','accounting_group_id','financial_account_id',
      'description','receipt_url','remarks','reason']))
    THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  END LOOP;
  IF pg_catalog.jsonb_typeof(p_input -> 'date') <> 'string'
    OR (p_input ->> 'date') !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    OR NOT private.subsidy_purchase_is_yen(p_input -> 'amount', false)
    OR NOT private.subsidy_purchase_is_uuid(p_input -> 'accounting_group_id')
    OR NOT private.subsidy_purchase_is_uuid(p_input -> 'financial_account_id')
    OR pg_catalog.jsonb_typeof(p_input -> 'description') <> 'string'
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  v_date := p_input ->> 'date';
  BEGIN
    IF pg_catalog.to_char(v_date::date, 'YYYY-MM-DD') IS DISTINCT FROM v_date THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;
  EXCEPTION WHEN invalid_datetime_format OR datetime_field_overflow THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END;
  v_description := pg_catalog.btrim(p_input ->> 'description');
  IF v_description = '' OR pg_catalog.char_length(v_description) > 1000 THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  IF p_input ? 'receipt_url' AND pg_catalog.jsonb_typeof(p_input -> 'receipt_url') NOT IN ('string','null')
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  v_receipt := NULLIF(pg_catalog.btrim(p_input ->> 'receipt_url'), '');
  IF v_receipt IS NOT NULL AND pg_catalog.char_length(v_receipt) > 1024 THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  IF p_input ? 'remarks' AND pg_catalog.jsonb_typeof(p_input -> 'remarks') NOT IN ('string','null')
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  v_remarks := NULLIF(pg_catalog.btrim(p_input ->> 'remarks'), '');
  IF pg_catalog.char_length(COALESCE(v_remarks,'')) > 1000 THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  IF p_input ? 'reason' AND pg_catalog.jsonb_typeof(p_input -> 'reason') NOT IN ('string','null')
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  v_reason := NULLIF(pg_catalog.btrim(p_input ->> 'reason'), '');
  IF pg_catalog.char_length(COALESCE(v_reason,'')) > 1000 THEN
    RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
  END IF;
  IF v_receipt IS NOT NULL AND NOT public.is_receipt_path_owned_by_caller(v_receipt) THEN
    RAISE EXCEPTION 'subsidy_receipt_not_owned' USING ERRCODE = '42501';
  END IF;
  RETURN pg_catalog.jsonb_build_object(
    'date', v_date, 'amount', (p_input ->> 'amount')::integer,
    'accounting_group_id', (p_input ->> 'accounting_group_id')::uuid,
    'financial_account_id', (p_input ->> 'financial_account_id')::uuid,
    'description', v_description, 'receipt_url', v_receipt,
    'remarks', v_remarks, 'reason', v_reason);
END;
$$;

CREATE FUNCTION private.subsidy_grant_parse_completions(p_input jsonb, p_ids uuid[])
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY INVOKER
SET search_path = ''
AS $$
DECLARE
  v_row jsonb;
  v_rows jsonb := '[]'::jsonb;
BEGIN
  IF p_input IS NULL OR pg_catalog.jsonb_typeof(p_input) IS DISTINCT FROM 'array'
    OR pg_catalog.jsonb_array_length(p_input) <> pg_catalog.cardinality(p_ids)
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  FOR v_row IN SELECT e.value FROM pg_catalog.jsonb_array_elements(p_input) e(value)
  LOOP
    IF pg_catalog.jsonb_typeof(v_row) IS DISTINCT FROM 'object'
      OR (SELECT pg_catalog.array_agg(k.key ORDER BY k.key)
          FROM pg_catalog.jsonb_object_keys(v_row) k(key))
         IS DISTINCT FROM ARRAY['complete','subsidy_item_id']
      OR NOT private.subsidy_purchase_is_uuid(v_row -> 'subsidy_item_id')
      OR pg_catalog.jsonb_typeof(v_row -> 'complete') IS DISTINCT FROM 'boolean'
    THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
    v_rows := v_rows || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
      'subsidy_item_id', (v_row ->> 'subsidy_item_id')::uuid,
      'complete', (v_row ->> 'complete')::boolean));
  END LOOP;
  IF (SELECT count(DISTINCT x.value ->> 'subsidy_item_id')
      FROM pg_catalog.jsonb_array_elements(v_rows) x(value)) <> pg_catalog.jsonb_array_length(v_rows)
    OR (SELECT pg_catalog.array_agg((x.value ->> 'subsidy_item_id')::uuid ORDER BY (x.value ->> 'subsidy_item_id')::uuid)
        FROM pg_catalog.jsonb_array_elements(v_rows) x(value)) IS DISTINCT FROM
       (SELECT pg_catalog.array_agg(i ORDER BY i) FROM pg_catalog.unnest(p_ids) i)
  THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
  RETURN (SELECT pg_catalog.jsonb_agg(x.value ORDER BY (x.value ->> 'subsidy_item_id')::uuid)
          FROM pg_catalog.jsonb_array_elements(v_rows) x(value));
END;
$$;

CREATE FUNCTION private.subsidy_grant_aggregates(p_item_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  WITH grant_transactions AS (
    SELECT t.id, t.amount, t.transaction_kind, t.approval_status, t.deleted_at,
      t.transfer_id, t.subsidy_item_id,
      count(*) AS grant_link_count,
      (SELECT count(*) FROM public.subsidy_item_links all_links
       WHERE all_links.transaction_id = t.id) AS total_link_count,
      sum(l.allocated_amount::bigint) AS allocation_total,
      sum(l.allocated_amount::bigint) FILTER (WHERE l.subsidy_item_id = p_item_id) AS item_amount
    FROM public.subsidy_item_links l
    JOIN public.transactions t ON t.id = l.transaction_id
    WHERE l.role = 'grant'
      AND l.transaction_id IN (SELECT x.transaction_id FROM public.subsidy_item_links x
                               WHERE x.subsidy_item_id = p_item_id AND x.role = 'grant')
    GROUP BY t.id
  ), valid AS (
    SELECT * FROM grant_transactions
    WHERE deleted_at IS NULL AND transaction_kind = 'income' AND amount > 0
      AND grant_link_count > 0 AND grant_link_count = total_link_count
      AND allocation_total = amount::bigint
      AND transfer_id IS NULL AND subsidy_item_id IS NULL
  ), totals AS (
    SELECT
      COALESCE((SELECT sum(item_amount) FROM valid WHERE approval_status = 'received'), 0)::bigint AS received_total,
      COALESCE((SELECT sum(item_amount) FROM grant_transactions
        WHERE deleted_at IS NULL AND approval_status = 'pending'), 0)::bigint AS pending_total,
      (SELECT count(*) FROM valid WHERE approval_status = 'received')::bigint AS received_count,
      (SELECT count(*) FROM grant_transactions
        WHERE deleted_at IS NULL AND approval_status = 'pending')::bigint AS pending_count,
      (SELECT count(*) FROM valid WHERE approval_status = 'received')::bigint AS valid_received_count,
      count(*) FILTER (WHERE approval_status = 'received' AND (deleted_at IS NOT NULL
        OR transaction_kind <> 'income' OR amount <= 0 OR grant_link_count <> total_link_count
        OR allocation_total <> amount::bigint OR transfer_id IS NOT NULL OR subsidy_item_id IS NOT NULL))::bigint AS invalid_received_count
    FROM grant_transactions
  ), history AS (
    SELECT count(*)::bigint AS historical_count
    FROM public.subsidy_item_links l WHERE l.subsidy_item_id = p_item_id AND l.role = 'grant'
  ), purchase AS (
    SELECT COALESCE((private.subsidy_linked_receipt_evidence(p_item_id) ->> 'confirmed_total')::bigint, 0) AS total
  )
  SELECT pg_catalog.jsonb_build_object(
    'received_total', totals.received_total,
    'pending_grant_total', totals.pending_total,
    'confirmed_grant_count', totals.received_count,
    'pending_grant_count', totals.pending_count,
    'valid_received_count', totals.valid_received_count,
    'invalid_received_count', totals.invalid_received_count,
    'historical_grant_link_count', history.historical_count,
    'club_burden', purchase.total - totals.received_total,
    'correction_in_progress', totals.received_total > 0 AND EXISTS (
      SELECT 1 FROM public.subsidy_items si WHERE si.id = p_item_id AND si.status <> 'paid'))
  FROM totals, history, purchase;
$$;

ALTER FUNCTION private.subsidy_grant_actor(boolean) OWNER TO postgres;
ALTER FUNCTION private.subsidy_grant_parse_allocations(jsonb) OWNER TO postgres;
ALTER FUNCTION private.subsidy_grant_parse_input(jsonb) OWNER TO postgres;
ALTER FUNCTION private.subsidy_grant_parse_completions(jsonb,uuid[]) OWNER TO postgres;
ALTER FUNCTION private.subsidy_grant_aggregates(uuid) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_grant_actor(boolean),
  private.subsidy_grant_parse_allocations(jsonb), private.subsidy_grant_parse_input(jsonb),
  private.subsidy_grant_parse_completions(jsonb,uuid[]), private.subsidy_grant_aggregates(uuid)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.subsidy_grant_item_results(
  p_ids uuid[], p_operation text, p_transaction_id uuid,
  p_completions jsonb, p_projected boolean
)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
    'id', si.id,
    'status', projected.status,
    'version', si.version + CASE WHEN p_projected THEN 1 ELSE 0 END,
    'received_total', projected.received_total,
    'pending_grant_total', projected.pending_total,
    'correction_in_progress', projected.received_total > 0 AND projected.status <> 'paid',
    'club_burden', COALESCE((stats ->> 'club_burden')::bigint, 0)
      + (COALESCE((stats ->> 'received_total')::bigint, 0) - projected.received_total)
  ) ORDER BY si.id), '[]'::jsonb)
  FROM public.subsidy_items si
  CROSS JOIN LATERAL private.subsidy_grant_aggregates(si.id) stats
  CROSS JOIN LATERAL (
    SELECT
      CASE
        WHEN p_projected AND p_operation = 'void_subsidy_grant' AND si.status = 'paid' THEN 'receipt_submitted'::public.subsidy_status
        WHEN p_projected AND p_operation = 'complete_subsidy_grant_items' THEN 'paid'::public.subsidy_status
        WHEN p_projected AND p_operation = 'confirm_subsidy_grant'
          AND COALESCE((SELECT (c.value ->> 'complete')::boolean
            FROM pg_catalog.jsonb_array_elements(COALESCE(p_completions, '[]'::jsonb)) c(value)
            WHERE (c.value ->> 'subsidy_item_id')::uuid = si.id), false) THEN 'paid'::public.subsidy_status
        ELSE si.status
      END AS status,
      COALESCE((stats ->> 'received_total')::bigint, 0) + CASE
        WHEN p_projected AND p_operation = 'confirm_subsidy_grant' THEN COALESCE((
          SELECT l.allocated_amount::bigint FROM public.subsidy_item_links l
          WHERE l.transaction_id = p_transaction_id AND l.subsidy_item_id = si.id AND l.role = 'grant'), 0)
        WHEN p_projected AND p_operation = 'void_subsidy_grant' THEN -COALESCE((
          SELECT l.allocated_amount::bigint FROM public.subsidy_item_links l
          WHERE l.transaction_id = p_transaction_id AND l.subsidy_item_id = si.id AND l.role = 'grant'), 0)
        ELSE 0 END AS received_total,
      COALESCE((stats ->> 'pending_grant_total')::bigint, 0) + CASE
        WHEN p_projected AND p_operation IN ('confirm_subsidy_grant','cancel_subsidy_grant') THEN -COALESCE((
          SELECT l.allocated_amount::bigint FROM public.subsidy_item_links l
          WHERE l.transaction_id = p_transaction_id AND l.subsidy_item_id = si.id AND l.role = 'grant'), 0)
        ELSE 0 END AS pending_total
  ) projected
  WHERE si.id = ANY (p_ids);
$$;
ALTER FUNCTION private.subsidy_grant_item_results(uuid[],text,uuid,jsonb,boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_grant_item_results(uuid[],text,uuid,jsonb,boolean)
  FROM PUBLIC, anon, authenticated, service_role;

CREATE FUNCTION private.subsidy_grant_audit(
  p_operation_id uuid, p_table text, p_record_id text, p_actor uuid,
  p_old jsonb, p_new jsonb, p_rpc_name text, p_metadata jsonb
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
    p_table, p_record_id, CASE WHEN p_old IS NULL THEN 'INSERT' ELSE 'UPDATE' END, p_old,
    COALESCE(p_new, '{}'::jsonb) || pg_catalog.jsonb_build_object(
      '_rpc', pg_catalog.jsonb_build_object('name', p_rpc_name) || COALESCE(p_metadata, '{}'::jsonb)),
    p_actor, 'db_rpc', 'user', p_operation_id
  );
END;
$$;
ALTER FUNCTION private.subsidy_grant_audit(uuid,text,text,uuid,jsonb,jsonb,text,jsonb) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_grant_audit(uuid,text,text,uuid,jsonb,jsonb,text,jsonb)
  FROM PUBLIC, anon, authenticated, service_role;

-- Shared transaction boundary for the five public operations. Every mutation
-- and semantic audit row is inside this subtransaction; engine class-40
-- failures are converted to the stable 55000 conflict contract.
CREATE FUNCTION private.subsidy_grant_execute(
  p_operation text,
  p_transaction_id uuid DEFAULT NULL,
  p_expected_tx_version integer DEFAULT NULL,
  p_grant jsonb DEFAULT NULL,
  p_allocations jsonb DEFAULT NULL,
  p_item_completions jsonb DEFAULT NULL,
  p_expected_items jsonb DEFAULT NULL,
  p_reason text DEFAULT NULL,
  p_acknowledged boolean DEFAULT false,
  p_dry_run boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_actor uuid;
  v_is_admin boolean;
  v_grant jsonb;
  v_allocations jsonb;
  v_expected jsonb;
  v_completions jsonb;
  v_request jsonb;
  v_saved private.subsidy_grant_requests%ROWTYPE;
  v_tx public.transactions%ROWTYPE;
  v_tx_after public.transactions%ROWTYPE;
  v_item public.subsidy_items%ROWTYPE;
  v_ids uuid[] := '{}'::uuid[];
  v_ids_after uuid[] := '{}'::uuid[];
  v_tx_ids uuid[] := '{}'::uuid[];
  v_tx_ids_after uuid[] := '{}'::uuid[];
  v_operation_id uuid;
  v_reason text;
  v_reason_required boolean := false;
  v_group uuid;
  v_fy integer;
  v_fy_current boolean;
  v_item_past boolean;
  v_tx_past boolean;
  v_link_count bigint;
  v_grant_count bigint;
  v_items jsonb;
  v_items_before jsonb;
  v_result jsonb;
  v_warnings jsonb := '[]'::jsonb;
  v_blockers jsonb := '[]'::jsonb;
  v_stats jsonb;
  v_evidence jsonb;
  v_projected bigint;
  v_alloc integer;
  v_approved integer;
  v_purchase_total bigint;
  v_other_pending bigint;
  v_complete boolean;
  v_has_amount_overpay boolean;
  v_has_purchase_overpay boolean;
  v_short boolean;
  v_self_involved boolean;
  v_reopened uuid[] := '{}'::uuid[];
  v_filing_ids jsonb;
  v_after_approval public.approval_status;
  v_error text;
  v_constraint_name text;
  v_row record;
BEGIN
  BEGIN
    IF p_operation NOT IN ('create_subsidy_grant','confirm_subsidy_grant',
      'cancel_subsidy_grant','complete_subsidy_grant_items','void_subsidy_grant')
      OR p_dry_run IS NULL OR p_acknowledged IS NULL
    THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;

    SELECT a.actor_id, a.is_admin
    INTO v_actor, v_is_admin
    FROM private.subsidy_grant_actor(p_operation = 'void_subsidy_grant') a;
    v_reason := NULLIF(pg_catalog.btrim(COALESCE(p_reason, '')), '');
    IF pg_catalog.char_length(COALESCE(v_reason, '')) > 1000 THEN
      RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
    END IF;

    IF p_operation = 'create_subsidy_grant' THEN
      IF p_transaction_id IS NULL OR p_expected_tx_version IS NOT NULL
        OR p_item_completions IS NOT NULL OR p_reason IS NOT NULL
        OR p_acknowledged IS DISTINCT FROM false OR p_dry_run IS DISTINCT FROM false
      THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      v_grant := private.subsidy_grant_parse_input(p_grant);
      v_allocations := private.subsidy_grant_parse_allocations(p_allocations);
      v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
      v_ids := private.subsidy_purchase_allocation_ids(v_allocations);
      IF private.subsidy_purchase_allocation_total(v_allocations) <> (v_grant ->> 'amount')::bigint THEN
        RAISE EXCEPTION 'subsidy_grant_allocation_mismatch' USING ERRCODE = '22023';
      END IF;
      v_request := pg_catalog.jsonb_build_object('grant', v_grant, 'allocations', v_allocations);

      -- This UUID-key lock is the create reservation and is acquired before any
      -- item lock. Same-UUID callers then either replay or receive conflict.
      PERFORM pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_transaction_id::text, 4307));
      SELECT r.* INTO v_saved FROM private.subsidy_grant_requests r
      WHERE r.transaction_id = p_transaction_id;
      IF FOUND THEN
        IF v_saved.actor_id IS DISTINCT FROM v_actor OR v_saved.request_payload IS DISTINCT FROM v_request THEN
          RAISE EXCEPTION 'subsidy_grant_idempotency_conflict' USING ERRCODE = '55000';
        END IF;
        IF NOT private.subsidy_purchase_items_visible(v_ids, v_actor, v_is_admin)
          OR EXISTS (SELECT 1 FROM public.subsidy_items si
            WHERE si.id = ANY(v_ids) AND NOT public.can_file_into_group(si.accounting_group_id))
        THEN RAISE EXCEPTION 'subsidy_grant_not_found' USING ERRCODE = 'P0002'; END IF;
        RETURN v_saved.result_payload || pg_catalog.jsonb_build_object('replayed', true);
      END IF;
      IF EXISTS (SELECT 1 FROM public.transactions t WHERE t.id = p_transaction_id) THEN
        RAISE EXCEPTION 'subsidy_grant_idempotency_conflict' USING ERRCODE = '55000';
      END IF;
      IF NOT private.subsidy_linked_ledger_enabled() THEN
        RAISE EXCEPTION 'subsidy_linked_feature_disabled' USING ERRCODE = '42501';
      END IF;
      PERFORM private.subsidy_purchase_lock_items(v_ids, v_actor, v_is_admin);
      BEGIN
        PERFORM private.subsidy_purchase_check_expected(v_expected, v_ids);
      EXCEPTION WHEN SQLSTATE '55000' THEN
        RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
      END;
      IF (SELECT count(*) FROM pg_catalog.jsonb_array_elements(v_expected)) <> pg_catalog.cardinality(v_ids) THEN
        RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
      END IF;
      v_group := (v_grant ->> 'accounting_group_id')::uuid;
      IF NOT public.can_file_into_group(v_group) THEN
        RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
      END IF;
      IF NOT EXISTS (SELECT 1 FROM public.financial_accounts fa
        WHERE fa.id = (v_grant ->> 'financial_account_id')::uuid AND fa.is_active IS TRUE)
      THEN RAISE EXCEPTION 'subsidy_grant_wallet_invalid' USING ERRCODE = '22023'; END IF;
      SELECT count(*), min(f.year), bool_or(f.is_current IS TRUE)
      INTO v_link_count, v_fy, v_fy_current
      FROM public.fiscal_years f
      WHERE (v_grant ->> 'date')::date BETWEEN f.start_date AND f.end_date;
      IF v_link_count <> 1 THEN RAISE EXCEPTION 'subsidy_grant_date_invalid' USING ERRCODE = '22023'; END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.deleted_at IS NOT NULL OR si.ledger_mode IS DISTINCT FROM 'linked'))
      THEN RAISE EXCEPTION 'subsidy_item_not_found' USING ERRCODE = 'P0002'; END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND si.accounting_group_id IS DISTINCT FROM v_group)
      THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND si.status IS DISTINCT FROM 'receipt_submitted')
      THEN RAISE EXCEPTION 'subsidy_grant_item_not_submitted' USING ERRCODE = '42501'; END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.filing_locked IS DISTINCT FROM true
          OR NOT EXISTS (SELECT 1 FROM public.subsidy_item_filings f WHERE f.subsidy_item_id = si.id)))
      THEN RAISE EXCEPTION 'subsidy_grant_filing_required' USING ERRCODE = '42501'; END IF;
      SELECT EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND NOT private.subsidy_purchase_year_is_current(si.fiscal_year_id)) INTO v_item_past;
      v_tx_past := NOT COALESCE(v_fy_current, false);
      IF (v_item_past OR v_tx_past) AND NOT v_is_admin THEN
        RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
      END IF;
      IF (v_item_past OR v_tx_past) AND v_is_admin
        AND NULLIF(pg_catalog.btrim(COALESCE(v_grant ->> 'reason','')), '') IS NULL
      THEN RAISE EXCEPTION 'subsidy_reason_required' USING ERRCODE = '22023'; END IF;
      v_reason_required := v_item_past OR v_tx_past;
      IF v_item_past OR v_tx_past THEN
        v_warnings := pg_catalog.jsonb_build_array('grant_past_year_change');
      END IF;

      BEGIN
        INSERT INTO public.transactions (
          id, date, amount, description, accounting_group_id, fiscal_year_id,
          financial_account_id, transaction_kind, approval_status, created_by,
          approved_by, approved_at, rejected_reason, subsidy_item_id, transfer_id,
          receipt_url, remarks
        ) VALUES (
          p_transaction_id, (v_grant ->> 'date')::date, (v_grant ->> 'amount')::integer,
          v_grant ->> 'description', v_group, v_fy,
          (v_grant ->> 'financial_account_id')::uuid, 'income', 'pending', v_actor,
          NULL, NULL, NULL, NULL, NULL, v_grant ->> 'receipt_url', v_grant ->> 'remarks'
        ) RETURNING * INTO v_tx_after;
      EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint_name = CONSTRAINT_NAME;
        IF v_constraint_name = 'transactions_pkey' THEN
          RAISE EXCEPTION 'subsidy_grant_idempotency_conflict' USING ERRCODE = '55000';
        END IF;
        RAISE;
      END;
      INSERT INTO public.subsidy_item_links (
        subsidy_item_id, transaction_id, role, allocated_amount, created_by
      )
      SELECT (x.value ->> 'subsidy_item_id')::uuid, p_transaction_id,
        'grant', (x.value ->> 'allocated_amount')::integer, v_actor
      FROM pg_catalog.jsonb_array_elements(v_allocations) x(value)
      ORDER BY (x.value ->> 'subsidy_item_id')::uuid;
      UPDATE public.subsidy_items si
      SET grant_revision = si.grant_revision + 1, updated_at = pg_catalog.now()
      WHERE si.id = ANY(v_ids);
      v_operation_id := pg_catalog.gen_random_uuid();
      v_items := private.subsidy_grant_item_results(v_ids, p_operation, p_transaction_id, NULL, false);
      v_result := pg_catalog.jsonb_build_object(
        'schema_version', 1, 'operation', p_operation, 'transaction_id', p_transaction_id,
        'transaction_version', v_tx_after.version, 'approval_status', 'pending',
        'dry_run', false, 'applied', true, 'noop', false, 'replayed', false,
        'operation_id', v_operation_id, 'items', v_items, 'warnings', v_warnings,
        'blockers', '[]'::jsonb, 'can_execute', true, 'reason_required', v_reason_required,
        'old_receipt_url', NULL, 'new_receipt_url', v_tx_after.receipt_url);
      SELECT COALESCE(pg_catalog.jsonb_agg(f.id ORDER BY f.filing_no), '[]'::jsonb)
      INTO v_filing_ids FROM public.subsidy_item_filings f WHERE f.subsidy_item_id = ANY(v_ids);
      SELECT EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids) AND si.applicant_id = v_actor)
        OR v_tx_after.created_by = v_actor INTO v_self_involved;
      PERFORM private.subsidy_grant_audit(v_operation_id, 'transactions', p_transaction_id::text,
        v_actor, NULL, pg_catalog.jsonb_build_object('version', v_tx_after.version,
          'approval_status', 'pending', 'amount', v_tx_after.amount, 'date', v_tx_after.date,
          'financial_account_id', v_tx_after.financial_account_id), p_operation,
        pg_catalog.jsonb_build_object('reason', v_grant ->> 'reason', 'self_involved', v_self_involved,
          'transaction_before_version', NULL, 'transaction_after_version', v_tx_after.version,
          'approval_before', NULL, 'approval_after', 'pending', 'allocations', v_allocations,
          'expected_items', v_expected, 'item_states_after', v_items, 'filing_ids', v_filing_ids,
          'received_totals_before', '[]'::jsonb, 'received_totals_after', v_items, 'warning_keys', '[]'::jsonb));
      INSERT INTO private.subsidy_grant_requests(transaction_id, actor_id, request_payload, result_payload)
      VALUES (p_transaction_id, v_actor, v_request, v_result);
      RETURN v_result;
    END IF;

    IF p_operation = 'complete_subsidy_grant_items' THEN
      IF p_transaction_id IS NOT NULL OR p_expected_tx_version IS NOT NULL OR p_grant IS NOT NULL
        OR p_allocations IS NOT NULL OR p_item_completions IS NOT NULL
      THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
      v_ids := ARRAY(SELECT (x.value ->> 'id')::uuid FROM pg_catalog.jsonb_array_elements(v_expected) x(value)
                     ORDER BY (x.value ->> 'id')::uuid);
      IF pg_catalog.cardinality(v_ids) = 0 THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      v_tx_ids := ARRAY(SELECT DISTINCT l.transaction_id FROM public.subsidy_item_links l
        WHERE l.subsidy_item_id = ANY(v_ids) ORDER BY l.transaction_id);
      PERFORM t.id FROM public.transactions t WHERE t.id = ANY(v_tx_ids) ORDER BY t.id FOR UPDATE;
      PERFORM private.subsidy_purchase_lock_items(v_ids, v_actor, v_is_admin);
      v_tx_ids_after := ARRAY(SELECT DISTINCT l.transaction_id FROM public.subsidy_item_links l
        WHERE l.subsidy_item_id = ANY(v_ids) ORDER BY l.transaction_id);
      IF v_tx_ids_after IS DISTINCT FROM v_tx_ids THEN
        RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
      END IF;
      BEGIN
        PERFORM private.subsidy_purchase_check_expected(v_expected, v_ids);
      EXCEPTION WHEN SQLSTATE '55000' THEN
        RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
      END;
      v_reason := NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')), '');
      IF pg_catalog.char_length(COALESCE(v_reason,'')) > 1000 THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      SELECT EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND NOT private.subsidy_purchase_year_is_current(si.fiscal_year_id)) INTO v_item_past;
      SELECT EXISTS (SELECT 1 FROM public.transactions t JOIN public.fiscal_years fy ON fy.year = t.fiscal_year_id
        WHERE t.id = ANY(v_tx_ids) AND fy.is_current IS DISTINCT FROM true) INTO v_tx_past;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND NOT public.can_file_into_group(si.accounting_group_id)) THEN
        RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
      END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.deleted_at IS NOT NULL OR si.ledger_mode IS DISTINCT FROM 'linked'))
      THEN RAISE EXCEPTION 'subsidy_grant_not_found' USING ERRCODE = 'P0002'; END IF;
      IF (v_item_past OR v_tx_past) AND NOT v_is_admin THEN RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501'; END IF;
      IF (v_item_past OR v_tx_past) AND v_is_admin AND v_reason IS NULL THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
          pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL));
      END IF;
    ELSE
      IF p_transaction_id IS NULL OR p_expected_tx_version IS NULL OR p_expected_tx_version <= 0
        OR p_expected_items IS NULL
        OR (p_operation <> 'confirm_subsidy_grant' AND p_item_completions IS NOT NULL)
      THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      IF p_operation = 'confirm_subsidy_grant' AND (p_grant IS NOT NULL OR p_allocations IS NOT NULL) THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023';
      ELSIF p_operation IN ('cancel_subsidy_grant','void_subsidy_grant')
        AND (p_grant IS NOT NULL OR p_allocations IS NOT NULL)
      THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      IF p_operation = 'confirm_subsidy_grant' AND p_acknowledged IS NULL THEN
        RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      IF p_operation = 'void_subsidy_grant' AND p_acknowledged IS DISTINCT FROM true THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
          'code','subsidy_grant_recording_error_confirmation_required','field','recording_error_confirmed','subsidy_item_id',NULL));
      END IF;
      v_expected := private.subsidy_purchase_parse_expected(p_expected_items);
      v_reason := NULLIF(pg_catalog.btrim(COALESCE(p_reason,'')), '');
      IF pg_catalog.char_length(COALESCE(v_reason,'')) > 1000 THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      SELECT t.* INTO v_tx FROM public.transactions t WHERE t.id = p_transaction_id FOR UPDATE;
      IF NOT FOUND OR NOT private.subsidy_purchase_tx_visible(
        v_tx.created_by, v_tx.accounting_group_id, v_tx.deleted_at, v_actor, v_is_admin)
      THEN RAISE EXCEPTION 'subsidy_grant_not_found' USING ERRCODE = 'P0002'; END IF;
      v_ids := ARRAY(SELECT l.subsidy_item_id FROM public.subsidy_item_links l
        WHERE l.transaction_id = p_transaction_id AND l.role = 'grant' ORDER BY l.subsidy_item_id);
      SELECT count(*), count(*) FILTER (WHERE l.role = 'grant')
      INTO v_link_count, v_grant_count FROM public.subsidy_item_links l WHERE l.transaction_id = p_transaction_id;
      IF v_link_count = 0 OR v_link_count <> v_grant_count OR p_operation NOT IN
        ('confirm_subsidy_grant','cancel_subsidy_grant','void_subsidy_grant')
      THEN RAISE EXCEPTION 'subsidy_grant_not_found' USING ERRCODE = 'P0002'; END IF;
      PERFORM private.subsidy_purchase_lock_items(v_ids, v_actor, v_is_admin);
      v_ids_after := ARRAY(SELECT l.subsidy_item_id FROM public.subsidy_item_links l
        WHERE l.transaction_id = p_transaction_id AND l.role = 'grant' ORDER BY l.subsidy_item_id);
      IF v_ids_after IS DISTINCT FROM v_ids THEN RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000'; END IF;
      BEGIN
        PERFORM private.subsidy_purchase_check_expected(v_expected, v_ids);
      EXCEPTION WHEN SQLSTATE '55000' THEN
        RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
      END;
      IF v_tx.version IS DISTINCT FROM p_expected_tx_version THEN
        RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
      END IF;
      IF NOT public.can_file_into_group(v_tx.accounting_group_id) THEN
        RAISE EXCEPTION 'subsidy_group_filing_denied' USING ERRCODE = '42501';
      END IF;
      IF v_tx.transaction_kind IS DISTINCT FROM 'income' OR v_tx.amount <= 0
        OR v_tx.transfer_id IS NOT NULL OR v_tx.subsidy_item_id IS NOT NULL
        OR v_tx.deleted_at IS NOT NULL
        OR (SELECT COALESCE(sum(l.allocated_amount::bigint),0) FROM public.subsidy_item_links l
            WHERE l.transaction_id = p_transaction_id AND l.role = 'grant') <> v_tx.amount::bigint
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code','subsidy_grant_state_invalid','field',NULL,'subsidy_item_id',NULL)); END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.deleted_at IS NOT NULL OR si.ledger_mode IS DISTINCT FROM 'linked'
          OR si.accounting_group_id IS DISTINCT FROM v_tx.accounting_group_id
          OR NOT public.can_file_into_group(si.accounting_group_id)))
      THEN RAISE EXCEPTION 'subsidy_grant_not_found' USING ERRCODE = 'P0002'; END IF;
      SELECT EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND NOT private.subsidy_purchase_year_is_current(si.fiscal_year_id)) INTO v_item_past;
      SELECT NOT COALESCE(f.is_current,false) INTO v_tx_past
      FROM public.fiscal_years f WHERE f.year = v_tx.fiscal_year_id;
      IF (v_item_past OR COALESCE(v_tx_past,false)) AND NOT v_is_admin THEN
        RAISE EXCEPTION 'subsidy_past_year_denied' USING ERRCODE = '42501';
      END IF;
      IF (v_item_past OR COALESCE(v_tx_past,false)) AND v_is_admin AND v_reason IS NULL THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(
          pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL));
      END IF;
    END IF;

    -- State and amount checks shared by item-set operations.
    IF p_operation = 'confirm_subsidy_grant' THEN
      IF v_tx.approval_status IS DISTINCT FROM 'pending' THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
          'code','subsidy_grant_state_invalid','field',NULL,'subsidy_item_id',NULL));
      END IF;
      v_completions := private.subsidy_grant_parse_completions(p_item_completions, v_ids);
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND si.status IS DISTINCT FROM 'receipt_submitted')
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code','subsidy_grant_item_not_submitted','field',NULL,'subsidy_item_id',NULL)); END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.filing_locked IS DISTINCT FROM true
          OR NOT EXISTS (SELECT 1 FROM public.subsidy_item_filings f WHERE f.subsidy_item_id = si.id)))
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code','subsidy_grant_filing_required','field',NULL,'subsidy_item_id',NULL)); END IF;
    ELSIF p_operation = 'cancel_subsidy_grant' THEN
      v_reason_required := true;
      IF v_tx.approval_status IS DISTINCT FROM 'pending' THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
          'code','subsidy_grant_state_invalid','field',NULL,'subsidy_item_id',NULL));
      END IF;
      IF v_reason IS NULL THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL)); END IF;
    ELSIF p_operation = 'void_subsidy_grant' THEN
      v_reason_required := true;
      IF v_tx.approval_status IS DISTINCT FROM 'received' THEN
        v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
          'code','subsidy_grant_state_invalid','field',NULL,'subsidy_item_id',NULL));
      END IF;
      IF v_reason IS NULL THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL)); END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.filing_locked IS DISTINCT FROM true
          OR NOT EXISTS (SELECT 1 FROM public.subsidy_item_filings f WHERE f.subsidy_item_id = si.id)))
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code','subsidy_grant_filing_required','field',NULL,'subsidy_item_id',NULL)); END IF;
    ELSIF p_operation = 'complete_subsidy_grant_items' THEN
      v_reason_required := true;
      IF v_reason IS NULL THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL)); END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND si.status IS DISTINCT FROM 'receipt_submitted')
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code','subsidy_grant_item_not_submitted','field',NULL,'subsidy_item_id',NULL)); END IF;
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids)
        AND (si.filing_locked IS DISTINCT FROM true
          OR NOT EXISTS (SELECT 1 FROM public.subsidy_item_filings f WHERE f.subsidy_item_id = si.id)))
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
        'code','subsidy_grant_filing_required','field',NULL,'subsidy_item_id',NULL)); END IF;
    END IF;

    IF p_operation IN ('confirm_subsidy_grant','complete_subsidy_grant_items') THEN
      FOREACH v_group IN ARRAY v_ids LOOP
        SELECT si.* INTO v_item FROM public.subsidy_items si WHERE si.id = v_group;
        v_stats := private.subsidy_grant_aggregates(v_group);
        v_evidence := private.subsidy_linked_receipt_evidence(v_group);
        IF v_item.approved_amount IS NULL OR COALESCE((v_stats ->> 'invalid_received_count')::bigint,0) > 0
          OR COALESCE((v_evidence ->> 'invalid_count')::bigint,0) > 0
        THEN
          v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
            'code','subsidy_transition_consult_required','field',NULL,'subsidy_item_id',v_group));
          CONTINUE;
        END IF;
        IF p_operation = 'confirm_subsidy_grant' THEN
          SELECT l.allocated_amount INTO v_alloc FROM public.subsidy_item_links l
          WHERE l.transaction_id = p_transaction_id AND l.subsidy_item_id = v_group AND l.role = 'grant';
          v_projected := COALESCE((v_stats ->> 'received_total')::bigint,0) + v_alloc;
          SELECT COALESCE(count(*),0) INTO v_other_pending FROM public.subsidy_item_links l
          JOIN public.transactions t ON t.id = l.transaction_id
          WHERE l.subsidy_item_id = v_group AND l.role = 'grant' AND t.id <> p_transaction_id
            AND t.deleted_at IS NULL AND t.approval_status = 'pending';
          SELECT c.complete INTO v_complete FROM pg_catalog.jsonb_to_recordset(v_completions)
            AS c(subsidy_item_id uuid, complete boolean) WHERE c.subsidy_item_id = v_group;
          IF v_complete AND v_other_pending > 0 THEN
            v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
              'code','subsidy_grant_pending_completion_blocked','field','item_completions','subsidy_item_id',v_group));
          END IF;
          v_approved := v_item.approved_amount;
          v_purchase_total := COALESCE((v_evidence ->> 'confirmed_total')::bigint,0);
          v_short := v_complete AND v_projected < v_approved;
          v_has_amount_overpay := v_projected > v_approved;
          v_has_purchase_overpay := v_projected > v_purchase_total;
          IF v_short THEN
            v_reason_required := true;
            v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_short_final_payment');
            IF v_reason IS NULL THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
              pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',v_group)); END IF;
          END IF;
          IF v_has_amount_overpay THEN v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_over_approved_amount'); END IF;
          IF v_has_purchase_overpay THEN v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_over_purchase_total'); END IF;
          IF v_has_amount_overpay OR v_has_purchase_overpay THEN
            v_reason_required := true;
            IF p_acknowledged IS NOT TRUE THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
              pg_catalog.jsonb_build_object('code','subsidy_grant_overpayment_confirmation_required','field','overpayment_confirmed','subsidy_item_id',v_group)); END IF;
            IF v_reason IS NULL THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
              pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',v_group)); END IF;
          END IF;
        ELSE
          v_projected := COALESCE((v_stats ->> 'received_total')::bigint,0);
          IF COALESCE((v_stats ->> 'valid_received_count')::bigint,0) = 0
            OR v_projected <= 0
          THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
            'code','subsidy_grant_received_required','field',NULL,'subsidy_item_id',v_group)); END IF;
          IF COALESCE((v_stats ->> 'pending_grant_count')::bigint,0) > 0 THEN
            v_blockers := v_blockers || pg_catalog.jsonb_build_array(pg_catalog.jsonb_build_object(
              'code','subsidy_grant_pending_completion_blocked','field',NULL,'subsidy_item_id',v_group));
          END IF;
          v_approved := v_item.approved_amount;
          v_purchase_total := COALESCE((v_evidence ->> 'confirmed_total')::bigint,0);
          IF v_projected < v_approved THEN v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_short_final_payment'); END IF;
          IF v_projected > v_approved THEN v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_over_approved_amount'); END IF;
          IF v_projected > v_purchase_total THEN v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_over_purchase_total'); END IF;
        END IF;
      END LOOP;
      IF p_operation = 'confirm_subsidy_grant'
        AND p_acknowledged IS TRUE
        AND NOT EXISTS (SELECT 1 FROM pg_catalog.jsonb_array_elements(v_warnings) w(value)
          WHERE w.value IN ('"grant_over_approved_amount"'::jsonb, '"grant_over_purchase_total"'::jsonb))
      THEN RAISE EXCEPTION 'subsidy_invalid_input' USING ERRCODE = '22023'; END IF;
      IF p_operation = 'complete_subsidy_grant_items' THEN
        v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_zero_additional_payment');
        IF v_reason IS NULL AND NOT EXISTS (SELECT 1 FROM pg_catalog.jsonb_array_elements(v_blockers) b(value)
          WHERE b.value ->> 'field' = 'reason') THEN
          v_blockers := v_blockers || pg_catalog.jsonb_build_array(
            pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL));
        END IF;
      END IF;
    END IF;

    -- Past-year maintenance always carries an explicit reason, including
    -- confirmation and cancellation by an admin.
    IF p_operation <> 'create_subsidy_grant' THEN
      IF (v_item_past OR COALESCE(v_tx_past,false)) AND v_is_admin THEN
        v_reason_required := true;
      END IF;
      IF (v_item_past OR COALESCE(v_tx_past,false)) AND v_is_admin AND v_reason IS NULL
        AND NOT EXISTS (SELECT 1 FROM pg_catalog.jsonb_array_elements(v_blockers) b(value)
          WHERE b.value ->> 'field' = 'reason')
      THEN v_blockers := v_blockers || pg_catalog.jsonb_build_array(
        pg_catalog.jsonb_build_object('code','subsidy_reason_required','field','reason','subsidy_item_id',NULL)); END IF;
      IF (v_item_past OR COALESCE(v_tx_past,false)) AND v_is_admin THEN
        v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_past_year_change');
      END IF;
    END IF;

    IF p_operation = 'void_subsidy_grant' THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_confirmation_invalidated');
      IF EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids) AND si.status = 'paid') THEN
        v_warnings := v_warnings || pg_catalog.jsonb_build_array('grant_items_reopened');
      END IF;
    END IF;

    IF pg_catalog.jsonb_array_length(v_blockers) > 0 THEN
      IF p_dry_run THEN
        v_items := private.subsidy_grant_item_results(v_ids, p_operation, p_transaction_id, v_completions, true);
        RETURN pg_catalog.jsonb_build_object('schema_version',1,'operation',p_operation,
          'transaction_id',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE p_transaction_id END,
          'transaction_version',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx.version + 1 END,
          'approval_status',CASE WHEN p_operation = 'confirm_subsidy_grant' THEN 'received'
            WHEN p_operation = 'cancel_subsidy_grant' OR p_operation = 'void_subsidy_grant' THEN 'rejected'
            ELSE NULL END,
          'dry_run',true,'applied',false,'noop',false,'replayed',false,'operation_id',NULL,
          'items',v_items,'warnings',v_warnings,'blockers',v_blockers,'can_execute',false,
          'reason_required',v_reason_required,
          'old_receipt_url',v_tx.receipt_url,'new_receipt_url',v_tx.receipt_url);
      END IF;
      v_error := v_blockers -> 0 ->> 'code';
      IF v_error IN ('subsidy_reason_required', 'subsidy_grant_overpayment_confirmation_required',
          'subsidy_grant_recording_error_confirmation_required', 'subsidy_grant_state_invalid')
      THEN RAISE EXCEPTION '%', v_error USING ERRCODE = '22023';
      ELSIF v_error IN ('subsidy_grant_received_required', 'subsidy_grant_pending_completion_blocked',
          'subsidy_grant_item_not_submitted', 'subsidy_grant_filing_required',
          'subsidy_pending_grant_requires_cancel', 'subsidy_grant_prevents_unexecuted',
          'subsidy_transition_consult_required')
      THEN RAISE EXCEPTION '%', v_error USING ERRCODE = '42501';
      ELSE RAISE EXCEPTION '%', v_error USING ERRCODE = '55000'; END IF;
    END IF;

    -- No-op/dry-run preview is complete here. Successful mutations update each
    -- item once, combining status and grant_revision in one version bump.
    IF p_dry_run THEN
      v_items := private.subsidy_grant_item_results(v_ids, p_operation, p_transaction_id, v_completions, true);
      RETURN pg_catalog.jsonb_build_object('schema_version',1,'operation',p_operation,
        'transaction_id',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE p_transaction_id END,
        'transaction_version',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx.version + 1 END,
        'approval_status',CASE WHEN p_operation = 'confirm_subsidy_grant' THEN 'received'
          WHEN p_operation IN ('cancel_subsidy_grant','void_subsidy_grant') THEN 'rejected' ELSE NULL END,
        'dry_run',true,'applied',false,'noop',false,'replayed',false,'operation_id',NULL,
        'items',v_items,'warnings',v_warnings,'blockers','[]'::jsonb,'can_execute',true,
        'reason_required',v_reason_required,
        'old_receipt_url',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx.receipt_url END,
        'new_receipt_url',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx.receipt_url END);
    END IF;

    v_items_before := private.subsidy_grant_item_results(v_ids, p_operation, p_transaction_id, v_completions, false);
    SELECT EXISTS (SELECT 1 FROM public.subsidy_items si WHERE si.id = ANY(v_ids) AND si.applicant_id = v_actor)
      OR (p_operation <> 'complete_subsidy_grant_items' AND v_tx.created_by = v_actor)
      INTO v_self_involved;
    SELECT COALESCE(pg_catalog.jsonb_agg(f.id ORDER BY f.subsidy_item_id, f.filing_no), '[]'::jsonb)
    INTO v_filing_ids FROM public.subsidy_item_filings f WHERE f.subsidy_item_id = ANY(v_ids);

    IF p_operation = 'confirm_subsidy_grant' THEN
      UPDATE public.transactions t
      SET approval_status = 'received', approved_by = v_actor, approved_at = pg_catalog.now(),
          rejected_reason = NULL, updated_at = pg_catalog.now()
      WHERE t.id = p_transaction_id RETURNING t.* INTO v_tx_after;
      v_after_approval := 'received';
    ELSIF p_operation IN ('cancel_subsidy_grant','void_subsidy_grant') THEN
      UPDATE public.transactions t
      SET approval_status = 'rejected', approved_by = NULL, approved_at = NULL,
          rejected_reason = v_reason, updated_at = pg_catalog.now()
      WHERE t.id = p_transaction_id RETURNING t.* INTO v_tx_after;
      v_after_approval := 'rejected';
    END IF;

    FOR v_row IN
      SELECT si.id, si.status, si.version,
        CASE WHEN p_operation = 'confirm_subsidy_grant'
          THEN EXISTS (SELECT 1 FROM pg_catalog.jsonb_array_elements(v_completions) c(value)
            WHERE (c.value ->> 'subsidy_item_id')::uuid = si.id AND (c.value ->> 'complete')::boolean)
          ELSE false END AS should_complete
      FROM public.subsidy_items si WHERE si.id = ANY(v_ids) ORDER BY si.id
    LOOP
      IF p_operation IN ('confirm_subsidy_grant','cancel_subsidy_grant','void_subsidy_grant',
          'complete_subsidy_grant_items') THEN
        UPDATE public.subsidy_items si
        SET status = CASE
              WHEN p_operation = 'confirm_subsidy_grant' AND v_row.should_complete THEN 'paid'::public.subsidy_status
              WHEN p_operation = 'complete_subsidy_grant_items' THEN 'paid'::public.subsidy_status
              WHEN p_operation = 'void_subsidy_grant' AND si.status = 'paid' THEN 'receipt_submitted'::public.subsidy_status
              ELSE si.status END,
            grant_revision = si.grant_revision + 1,
            updated_at = pg_catalog.now()
        WHERE si.id = v_row.id;
      END IF;
      IF p_operation = 'void_subsidy_grant' AND v_row.status = 'paid' THEN
        v_reopened := v_reopened || v_row.id;
      END IF;
    END LOOP;

    v_operation_id := pg_catalog.gen_random_uuid();
    v_items := private.subsidy_grant_item_results(v_ids, p_operation, p_transaction_id, v_completions, false);
    -- One semantic transaction event for create/confirm/cancel/void. The
    -- complete-existing RPC emits only item events.
    IF p_operation <> 'complete_subsidy_grant_items' THEN
      PERFORM private.subsidy_grant_audit(v_operation_id, 'transactions', p_transaction_id::text,
        v_actor, pg_catalog.jsonb_build_object('version',v_tx.version,
          'approval_status',v_tx.approval_status,'amount',v_tx.amount,'date',v_tx.date,
          'financial_account_id',v_tx.financial_account_id),
        pg_catalog.jsonb_build_object('version',v_tx_after.version,'approval_status',v_tx_after.approval_status,
          'amount',v_tx_after.amount,'date',v_tx_after.date,
          'financial_account_id',v_tx_after.financial_account_id), p_operation,
        pg_catalog.jsonb_build_object('actor_id',v_actor,'reason',v_reason,'self_involved',v_self_involved,
          'transaction_before_version',v_tx.version,'transaction_after_version',v_tx_after.version,
          'approval_before',v_tx.approval_status,'approval_after',v_tx_after.approval_status,
          'amount',v_tx.amount,'date',v_tx.date,'wallet_id',v_tx.financial_account_id,
          'allocations',(SELECT COALESCE(pg_catalog.jsonb_agg(pg_catalog.jsonb_build_object(
            'subsidy_item_id',l.subsidy_item_id,'allocated_amount',l.allocated_amount) ORDER BY l.subsidy_item_id),'[]'::jsonb)
            FROM public.subsidy_item_links l WHERE l.transaction_id=p_transaction_id AND l.role='grant'),
          'expected_items',v_expected,'item_states_before',v_items_before,'item_states_after',v_items,
          'filing_ids',v_filing_ids,'received_totals_before',v_items_before,'received_totals_after',v_items,
          'completion_flags',COALESCE(v_completions,'[]'::jsonb),'warning_keys',v_warnings,
          'overpayment_confirmed',p_acknowledged,'recording_error_confirmed',p_acknowledged,
          'reopened_item_ids',to_jsonb(v_reopened)));
    END IF;

    -- Emit an item event only where the grant operation actually changes the
    -- status. Every event shares the transaction event's operation_id.
    FOR v_row IN
      SELECT before_item.value AS before_item, after_item.value AS after_item
      FROM pg_catalog.jsonb_array_elements(v_items_before) before_item(value)
      JOIN pg_catalog.jsonb_array_elements(v_items) after_item(value)
        ON before_item.value ->> 'id' = after_item.value ->> 'id'
      WHERE before_item.value ->> 'status' IS DISTINCT FROM after_item.value ->> 'status'
      ORDER BY before_item.value ->> 'id'
    LOOP
      PERFORM private.subsidy_grant_audit(v_operation_id, 'subsidy_items', v_row.before_item ->> 'id',
        v_actor, pg_catalog.jsonb_build_object('status',v_row.before_item ->> 'status',
          'version',v_row.before_item -> 'version'),
        pg_catalog.jsonb_build_object('status',v_row.after_item ->> 'status',
          'version',v_row.after_item -> 'version'), p_operation,
        pg_catalog.jsonb_build_object('transition','grant_' || p_operation,
          'reason',v_reason,'self_involved',v_self_involved,
          'transaction_id',p_transaction_id,'received_total_before',v_row.before_item -> 'received_total',
          'received_total_after',v_row.after_item -> 'received_total',
          'filing_ids',v_filing_ids,'warning_keys',v_warnings));
    END LOOP;

    RETURN pg_catalog.jsonb_build_object(
      'schema_version',1,'operation',p_operation,
      'transaction_id',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE p_transaction_id END,
      'transaction_version',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx_after.version END,
      'approval_status',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_after_approval END,
      'dry_run',false,'applied',true,'noop',false,'replayed',false,'operation_id',v_operation_id,
      'items',v_items,'warnings',v_warnings,'blockers','[]'::jsonb,'can_execute',true,
      'reason_required',v_reason_required,
      'old_receipt_url',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx.receipt_url END,
      'new_receipt_url',CASE WHEN p_operation = 'complete_subsidy_grant_items' THEN NULL ELSE v_tx_after.receipt_url END);
  EXCEPTION
    WHEN deadlock_detected OR serialization_failure THEN
      RAISE EXCEPTION 'subsidy_grant_conflict' USING ERRCODE = '55000';
  END;
END;
$$;
ALTER FUNCTION private.subsidy_grant_execute(text,uuid,integer,jsonb,jsonb,jsonb,jsonb,text,boolean,boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION private.subsidy_grant_execute(text,uuid,integer,jsonb,jsonb,jsonb,jsonb,text,boolean,boolean)
  FROM PUBLIC, anon, authenticated, service_role;

-- Public API: one signature per operation, all returned values are versioned
-- jsonb. Public callers never receive access to the private mutation engine.
CREATE FUNCTION public.create_subsidy_grant(
  p_transaction_id uuid,
  p_grant jsonb,
  p_allocations jsonb,
  p_expected_items jsonb
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.subsidy_grant_execute('create_subsidy_grant', p_transaction_id,
    NULL, p_grant, p_allocations, NULL, p_expected_items, NULL, false, false);
$$;

CREATE FUNCTION public.confirm_subsidy_grant(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_item_completions jsonb,
  p_expected_items jsonb,
  p_reason text DEFAULT NULL,
  p_overpayment_confirmed boolean DEFAULT false,
  p_dry_run boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.subsidy_grant_execute('confirm_subsidy_grant', p_transaction_id,
    p_expected_tx_version, NULL, NULL, p_item_completions, p_expected_items,
    p_reason, p_overpayment_confirmed, p_dry_run);
$$;

CREATE FUNCTION public.cancel_subsidy_grant(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text,
  p_dry_run boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.subsidy_grant_execute('cancel_subsidy_grant', p_transaction_id,
    p_expected_tx_version, NULL, NULL, NULL, p_expected_items, p_reason, false, p_dry_run);
$$;

CREATE FUNCTION public.complete_subsidy_grant_items(
  p_expected_items jsonb,
  p_reason text DEFAULT NULL,
  p_dry_run boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.subsidy_grant_execute('complete_subsidy_grant_items', NULL,
    NULL, NULL, NULL, NULL, p_expected_items, p_reason, false, p_dry_run);
$$;

CREATE FUNCTION public.void_subsidy_grant(
  p_transaction_id uuid,
  p_expected_tx_version integer,
  p_expected_items jsonb,
  p_reason text,
  p_recording_error_confirmed boolean,
  p_dry_run boolean DEFAULT false
)
RETURNS jsonb
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT private.subsidy_grant_execute('void_subsidy_grant', p_transaction_id,
    p_expected_tx_version, NULL, NULL, NULL, p_expected_items, p_reason,
    p_recording_error_confirmed, p_dry_run);
$$;

ALTER FUNCTION public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb) OWNER TO postgres;
ALTER FUNCTION public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean) OWNER TO postgres;
ALTER FUNCTION public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean) OWNER TO postgres;
ALTER FUNCTION public.complete_subsidy_grant_items(jsonb,text,boolean) OWNER TO postgres;
ALTER FUNCTION public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb),
  public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean),
  public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean),
  public.complete_subsidy_grant_items(jsonb,text,boolean),
  public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean)
  FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.create_subsidy_grant(uuid,jsonb,jsonb,jsonb),
  public.confirm_subsidy_grant(uuid,integer,jsonb,jsonb,text,boolean,boolean),
  public.cancel_subsidy_grant(uuid,integer,jsonb,text,boolean),
  public.complete_subsidy_grant_items(jsonb,text,boolean),
  public.void_subsidy_grant(uuid,integer,jsonb,text,boolean,boolean)
  TO authenticated;

DO $verify$
BEGIN
  IF (SELECT count(*) FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname = 'set_subsidy_status') <> 1 THEN
    RAISE EXCEPTION 'PR7 must preserve exactly one set_subsidy_status overload';
  END IF;
  IF (SELECT count(*) FROM pg_catalog.pg_proc p JOIN pg_catalog.pg_namespace n ON n.oid = p.pronamespace
      WHERE n.nspname = 'public' AND p.proname IN ('create_subsidy_grant','confirm_subsidy_grant',
        'cancel_subsidy_grant','complete_subsidy_grant_items','void_subsidy_grant')) <> 5 THEN
    RAISE EXCEPTION 'PR7 expected exactly five public grant RPCs';
  END IF;
  IF EXISTS (SELECT 1 FROM public.subsidy_items WHERE grant_revision <> 0)
    OR EXISTS (SELECT 1 FROM private.subsidy_grant_requests)
  THEN RAISE EXCEPTION 'PR7 migration unexpectedly changed existing business state'; END IF;
  IF (SELECT value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled') IS DISTINCT FROM 'false' THEN
    RAISE EXCEPTION 'PR7 must leave the linked ledger flag false';
  END IF;
END;
$verify$;

-- Rebase the PR6c linked classifier in place. The definition lookup is pinned
-- to the sole eight-argument status RPC's helper signature and every expected
-- anchor is checked so an unexpected predecessor fails the migration closed.
DO $classifier$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_catalog.replace(pg_catalog.pg_get_functiondef(
    'private.classify_linked_subsidy_status(uuid,public.subsidy_status,public.subsidy_status,integer,boolean,integer,integer,text,boolean,boolean,boolean,jsonb,bigint,bigint,integer)'::regprocedure), E'\r', '');

  v_old := $old$  v_live_purchase_count bigint := COALESCE((p_evidence ->> 'live_purchase_count')::bigint, 0);
  v_partial boolean := COALESCE((p_evidence ->> 'partial_purchase')::boolean, false);$old$;
  v_new := $new$  v_live_purchase_count bigint := COALESCE((p_evidence ->> 'live_purchase_count')::bigint, 0);
  v_grant_stats jsonb := private.subsidy_grant_aggregates(p_id);
  v_received_total bigint := COALESCE((v_grant_stats ->> 'received_total')::bigint, 0);
  v_pending_grant_total bigint := COALESCE((v_grant_stats ->> 'pending_grant_total')::bigint, 0);
  v_pending_grant_count bigint := COALESCE((v_grant_stats ->> 'pending_grant_count')::bigint, 0);
  v_historical_grant_count bigint := COALESCE((v_grant_stats ->> 'historical_grant_link_count')::bigint, 0);
  v_valid_received_count bigint := COALESCE((v_grant_stats ->> 'valid_received_count')::bigint, 0);
  v_invalid_received_count bigint := COALESCE((v_grant_stats ->> 'invalid_received_count')::bigint, 0);
  v_partial boolean := COALESCE((p_evidence ->> 'partial_purchase')::boolean, false);$new$;
  IF pg_catalog.strpos(v_definition, v_old) = 0 THEN
    RAISE EXCEPTION 'PR7 expected PR6c linked classifier declaration';
  END IF;
  v_definition := pg_catalog.replace(v_definition, v_old, v_new);

  v_old := $old$  -- PR2 precedence (no-op, forbidden non-A -> R), then overlays O1-O7.
  IF v_is_noop THEN
    v_class := 'allow';
  ELSIF p_to = 'rejected' AND p_from <> 'accounting_received' THEN
    v_class := 'forbidden';
    v_class_blocker := 'subsidy_rejected_from_invalid';
  ELSIF COALESCE(p_grant_link_count, 0) > 0 THEN
    -- O1: grants belong to PR7.
    v_class := 'consult';
    v_class_blocker := 'linked_lifecycle_not_available';
  ELSIF p_filing_locked AND p_to = ANY (c_pre_approval) THEN
    -- O2: already submitted to the support office.
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_filing_locked AND p_to = 'approved'
    AND p_requested_approved_amount IS NOT NULL
    AND p_requested_approved_amount IS DISTINCT FROM p_approved_amount
  THEN
    -- O3: the approved amount was already reported.
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_from = 'paid' OR p_to = 'paid' THEN
    -- O4
    v_class := 'consult';
    v_class_blocker := 'linked_lifecycle_not_available';
  ELSIF p_from = ANY (c_pre_approval) AND p_to IN ('receipt_received', 'receipt_submitted') THEN
    -- O5: purchases can only be linked at approved (PR5 Q2 = A).
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_to = 'pending' AND v_purchase_link_count > 0 THEN
    -- O6: PR6 Q3 = A.
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF (p_from, p_to) IN ($old$;
  v_new := $new$  -- Preserve the no-op and legacy invalid-rejection precedence. Grant rules
  -- replace the PR6 blanket O1/O4 overlays with receipt-aware transitions.
  IF v_is_noop THEN
    v_class := 'allow';
  ELSIF p_to = 'rejected' AND p_from <> 'accounting_received' THEN
    v_class := 'forbidden';
    v_class_blocker := 'subsidy_rejected_from_invalid';
  ELSIF p_to = 'paid' THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_grant_rpc_required';
  ELSIF v_pending_grant_count > 0 THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_pending_grant_requires_cancel';
  ELSIF p_from = 'paid' AND (v_valid_received_count = 0 OR v_invalid_received_count > 0) THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF v_received_total > 0 AND p_to = 'unexecuted' THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_grant_prevents_unexecuted';
  ELSIF p_filing_locked AND p_to = 'approved'
    AND p_requested_approved_amount IS NOT NULL
    AND p_requested_approved_amount IS DISTINCT FROM p_approved_amount
  THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_from = 'paid' AND p_to = ANY (c_pre_approval) THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_from = 'paid' AND p_to IN ('receipt_submitted', 'receipt_received', 'approved') THEN
    v_class := 'warn';
  ELSIF p_from = 'paid' THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_filing_locked AND p_to = ANY (c_pre_approval) THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_from = ANY (c_pre_approval) AND p_to IN ('receipt_received', 'receipt_submitted') THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF p_to = 'pending' AND v_purchase_link_count + v_historical_grant_count > 0 THEN
    v_class := 'consult';
    v_class_blocker := 'subsidy_transition_consult_required';
  ELSIF (p_from, p_to) IN ($new$;
  IF pg_catalog.strpos(v_definition, v_old) = 0 THEN
    RAISE EXCEPTION 'PR7 expected PR6c classifier overlay';
  END IF;
  v_definition := pg_catalog.replace(v_definition, v_old, v_new);

  v_old := $old$    IF v_purchase_link_count > 0 THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('linked_purchases_preserved');
    END IF;$old$;
  v_new := $new$    IF v_purchase_link_count > 0 THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('linked_purchases_preserved');
    END IF;
    IF v_received_total > 0 AND p_to IN ('receipt_submitted','receipt_received','approved') THEN
      v_warnings := v_warnings || pg_catalog.jsonb_build_array('transactions_preserved');
    END IF;$new$;
  IF pg_catalog.strpos(v_definition, v_old) = 0 THEN
    RAISE EXCEPTION 'PR7 expected PR6c warning block';
  END IF;
  v_definition := pg_catalog.replace(v_definition, v_old, v_new);

  v_old := $old$      'grant_link_count', COALESCE(p_grant_link_count, 0),
      'filing_count', COALESCE(p_filing_count, 0),$old$;
  v_new := $new$      'grant_link_count', COALESCE(p_grant_link_count, 0),
      'received_total', v_received_total,
      'confirmed_grant_count', COALESCE((v_grant_stats ->> 'confirmed_grant_count')::bigint, 0),
      'pending_grant_count', v_pending_grant_count,
      'pending_grant_total', v_pending_grant_total,
      'correction_in_progress', v_received_total > 0 AND p_from <> 'paid',
      'historical_grant_link_count', v_historical_grant_count,
      'filing_count', COALESCE(p_filing_count, 0),$new$;
  IF pg_catalog.strpos(v_definition, v_old) = 0 THEN
    RAISE EXCEPTION 'PR7 expected PR6c linked evidence result';
  END IF;
  v_definition := pg_catalog.replace(v_definition, v_old, v_new);
  EXECUTE v_definition;
END;
$classifier$;

-- Keep stable status RPC error keys for new linked blockers. This narrowly
-- patches only the PR6c CASE that converts dry-run blockers into SQL errors.
DO $status_errors$
DECLARE
  v_definition text;
  v_old text;
  v_new text;
BEGIN
  v_definition := pg_catalog.replace(pg_catalog.pg_get_functiondef(
    'public.set_subsidy_status(uuid,public.subsidy_status,integer,public.subsidy_status,text,integer,boolean,boolean)'::regprocedure), E'\r', '');
  v_old := $old$        WHEN 'subsidy_purchase_partial_confirmation_required' THEN
          RAISE EXCEPTION 'subsidy_purchase_partial_confirmation_required' USING ERRCODE = '22023';
        WHEN 'subsidy_reason_required' THEN$old$;
  v_new := $new$        WHEN 'subsidy_purchase_partial_confirmation_required' THEN
          RAISE EXCEPTION 'subsidy_purchase_partial_confirmation_required' USING ERRCODE = '22023';
        WHEN 'subsidy_grant_rpc_required' THEN
          RAISE EXCEPTION 'subsidy_grant_rpc_required' USING ERRCODE = '42501';
        WHEN 'subsidy_grant_prevents_unexecuted' THEN
          RAISE EXCEPTION 'subsidy_grant_prevents_unexecuted' USING ERRCODE = '42501';
        WHEN 'subsidy_pending_grant_requires_cancel' THEN
          RAISE EXCEPTION 'subsidy_pending_grant_requires_cancel' USING ERRCODE = '42501';
        WHEN 'subsidy_reason_required' THEN$new$;
  IF pg_catalog.strpos(v_definition, v_old) = 0 THEN
    RAISE EXCEPTION 'PR7 expected PR6c status error dispatch';
  END IF;
  EXECUTE pg_catalog.replace(v_definition, v_old, v_new);
END;
$status_errors$;

ALTER FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) FROM PUBLIC, anon, service_role;
GRANT EXECUTE ON FUNCTION public.set_subsidy_status(
  uuid, public.subsidy_status, integer, public.subsidy_status, text, integer, boolean, boolean
) TO authenticated;

COMMIT;
