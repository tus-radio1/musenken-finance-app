-- Issue #90, PR4b: dual-mode budget aggregation.
-- Spec: .claude/docs/plans/subsidy-pr4-spec.md section 5.
--
-- Legacy items keep their virtual rows. A legacy 未執行 (unexecuted) item
-- with actual_amount > 0 now yields one virtual expense row (all fiscal
-- years) and no income row; its legacy FK transactions are hidden only when
-- that row replaces them. Linked items produce no virtual rows: their real
-- transactions are counted once each, and grant income counts only once it
-- is received.
--
-- The access preamble, can_read_group filter, signature, owner and grants
-- are kept exactly as in 20261204180000.

BEGIN;

CREATE OR REPLACE FUNCTION public.get_budget_usage(p_fiscal_year_id integer)
RETURNS TABLE(accounting_group_id uuid, expenses numeric, pending numeric, income numeric)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Budget visibility permission required' USING ERRCODE = '42501';
  END IF;
  IF public.password_change_pending() THEN
    RAISE EXCEPTION 'Password change required' USING ERRCODE = '42501';
  END IF;
  IF public.is_tier7() THEN
    RAISE EXCEPTION 'Tier 7 users cannot read budget aggregates' USING ERRCODE = '42501';
  END IF;
  RETURN QUERY
  WITH legacy_items AS (
    SELECT si.id, si.status, si.accounting_group_id,
      COALESCE(si.actual_amount, 0) AS actual_amount,
      COALESCE(si.approved_amount, 0) AS approved_amount
    FROM public.subsidy_items AS si
    WHERE si.fiscal_year_id = p_fiscal_year_id
      AND si.deleted_at IS NULL
      AND si.ledger_mode = 'legacy_virtual'
      AND si.status IN ('approved', 'receipt_received', 'receipt_submitted', 'paid', 'unexecuted')
  ), hidden_fk_items AS (
    SELECT li.id FROM legacy_items AS li
    WHERE li.status <> 'unexecuted' OR li.actual_amount > 0
  ), subsidy_related_tx AS (
    SELECT DISTINCT ON (t.subsidy_item_id) t.subsidy_item_id, t.accounting_group_id
    FROM public.transactions AS t
    WHERE t.fiscal_year_id = p_fiscal_year_id AND t.subsidy_item_id IS NOT NULL
      AND t.deleted_at IS NULL
    ORDER BY t.subsidy_item_id, t.created_at ASC
  ), tx_rows AS (
    SELECT t.accounting_group_id, t.approval_status::text AS approval_status, t.amount,
      EXISTS (
        SELECT 1 FROM public.subsidy_item_links AS l
        WHERE l.transaction_id = t.id AND l.role = 'grant'
      ) AS is_subsidy_grant
    FROM public.transactions AS t
    WHERE t.fiscal_year_id = p_fiscal_year_id AND t.deleted_at IS NULL
      AND t.transaction_kind <> 'transfer'
      AND NOT EXISTS (SELECT 1 FROM hidden_fk_items AS h WHERE h.id = t.subsidy_item_id)
  ), subsidy_expense_rows AS (
    SELECT COALESCE(rt.accounting_group_id, li.accounting_group_id) AS accounting_group_id,
      'refunded'::text AS approval_status, -li.actual_amount AS amount, false AS is_subsidy_grant
    FROM legacy_items AS li LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = li.id
    WHERE li.actual_amount > 0
  ), subsidy_income_rows AS (
    SELECT COALESCE(rt.accounting_group_id, li.accounting_group_id) AS accounting_group_id,
      CASE WHEN li.status = 'paid' THEN 'refunded' ELSE 'approved' END::text AS approval_status,
      li.approved_amount AS amount, false AS is_subsidy_grant
    FROM legacy_items AS li LEFT JOIN subsidy_related_tx AS rt ON rt.subsidy_item_id = li.id
    WHERE li.status <> 'unexecuted' AND li.approved_amount > 0
  ), all_rows AS (
    SELECT * FROM tx_rows UNION ALL
    SELECT * FROM subsidy_expense_rows UNION ALL
    SELECT * FROM subsidy_income_rows
  )
  SELECT ar.accounting_group_id,
    COALESCE(SUM(CASE WHEN ar.approval_status IN ('refunded', 'receipt_received', 'received') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric,
    COALESCE(SUM(CASE WHEN ar.approval_status IN ('pending', 'accepted', 'approved') AND ar.amount < 0 THEN ABS(ar.amount) ELSE 0 END), 0)::numeric,
    COALESCE(SUM(CASE WHEN ar.amount > 0 AND ar.approval_status <> 'rejected'
                       AND (NOT ar.is_subsidy_grant OR ar.approval_status = 'received')
                      THEN ar.amount ELSE 0 END), 0)::numeric
  FROM all_rows AS ar
  WHERE ar.accounting_group_id IS NOT NULL
    AND public.can_read_group(ar.accounting_group_id)
  GROUP BY ar.accounting_group_id;
END;
$function$;
ALTER FUNCTION public.get_budget_usage(integer) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.get_budget_usage(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_budget_usage(integer) TO authenticated;

COMMIT;
