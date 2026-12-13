# Ledger read latency: set-based RLS for transactions and subsidy_items

Date: 2026-12-13. Base: `origin/develop` e6ea7fc. Author: general-purpose-opus (design only).
Background: `.claude/docs/research/issue-245-e2e-degradation.md`.

## TL;DR

- The cost is the per-row call of the SECURITY DEFINER helper
  `public.can_read_group(accounting_group_id)` (about 1-3 ms per row, not
  inlinable) in the SELECT policies of `transactions` and `subsidy_items`, plus
  the unwrapped `is_admin()` / `is_accounting_or_admin()` in the same policies.
  The `subsidy_item_links` read is slow only because its policy runs
  `EXISTS (... transactions ...)` / `EXISTS (... subsidy_items ...)`, which
  re-enters those per-row policies.
- Fix (one migration, no app change): add `public.readable_group_ids()
  RETURNS uuid[]` (STABLE, SECURITY DEFINER, `search_path = ''`, the set form of
  `can_read_group`) and rewrite 6 policies to
  `accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])`
  plus `(SELECT …)` wrapping of the row-independent helpers. Postgres evaluates
  each wrapped call once per statement (InitPlan).
- Measured locally (rolled back): team-group transaction read 517-3434 ms → 6-12 ms,
  link read 924-6455 ms → 7-49 ms, for every role. Visible row sets are identical
  for all 70 persona/claim combinations on the local DB, and all 48 pgTAP files
  give the same results before and after.
- `lib/ledger-data.ts` stays unchanged: after the policy fix every link-read shape
  costs 8-50 ms, so a rewrite adds risk (paging, parallelism) without benefit.
- No new index is needed.

## Problem

`readLedgerTransactions` (`lib/ledger-data.ts:236-409`) runs four PostgREST
reads in parallel through the user's RLS client, then one more:

| Read | Code | pg_stat_statements (local, mean / calls) |
|------|------|------------------------------------------|
| transactions page | `readGroupTransactions` `lib/ledger-data.ts:82-109` | 656 ms / 656 (max 5.26 s) |
| subsidy_item_links page (`transactions!inner` + `subsidy_items` embed) | `readGroupSubsidyLinks` `lib/ledger-data.ts:35-60` | 1964 ms / 653 |
| legacy subsidy_items page | `readGroupLegacySubsidyItems` `lib/ledger-data.ts:115-143` | 105 ms / 648 |
| confirmed purchase totals (links + `transactions!inner`) | `readConfirmedPurchaseAllocationTotals` `lib/ledger-data.ts:149-198` | 188 ms / 832 |

The cost grows linearly with the rows the policy has to inspect. It hits the
8 s statement timeout under load (3 timeouts seen during the #245 run). In
production today there are at most 49 live transactions per group per FY, so
users see roughly 0.1-0.3 s. It still grows every year, and each extra role
check adds to it.

## Current definitions (latest, origin/develop)

Later migrations redefine earlier ones. The definitions below are the live ones
(also checked against `pg_get_functiondef` / `pg_policies` on the local DB).
The two migrations the local DB has not applied yet (20261213100000 and
20261214100000) touch neither these helpers nor these policies.

### Helper functions (all `LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''`, owner postgres, EXECUTE revoked from PUBLIC/anon and granted to authenticated at `20261204180000_enforce_read_visibility.sql:256-281`)

| Function | Latest definition | Per-call work |
|----------|-------------------|---------------|
| `is_tier7()` | `20261204180000_enforce_read_visibility.sql:5` | user_roles⋈roles EXISTS |
| `is_active_member()` | `20261204180000_enforce_read_visibility.sql:18` | uid, `password_change_pending`, `is_tier7`, profiles EXISTS |
| `is_officer_reader()` | `20261204180000_enforce_read_visibility.sql:31` | `is_active_member` + user_roles⋈roles EXISTS (admin type or 会計/部長/副部長) |
| `can_read_group(uuid)` | `20261204180000_enforce_read_visibility.sql:45` | `is_active_member` AND EXISTS group with CASE officer→true, club→false, general/NULL→true, else role-mapped membership |
| `can_read_own_group_metadata(uuid)` | `20261204180000_enforce_read_visibility.sql:69` | not on the hot path |
| `is_admin()` | `20261204180000_enforce_read_visibility.sql:89` | pending-password, tier7, admin-type role EXISTS |
| `has_role(text)` | `20261204180000_enforce_read_visibility.sql:102` | |
| `is_club_group(uuid)` | `20261204180000_enforce_read_visibility.sql:115` | write policies only |
| `is_accounting_or_admin()` | `20261204180000_enforce_read_visibility.sql:126` | |
| `password_change_pending()` | `20261204120000_temp_password_gate.sql:51` (STABLE, not definer, reads JWT) | |

Calling a SECURITY DEFINER SQL function stops it from being inlined. Each call
runs its own executor, with its own nested `(SELECT …)` InitPlans. Wrapping the
**inner** calls in `(SELECT …)` therefore saves nothing when the outer function
is called once per row.

### SELECT policies on the ledger read path

| Table | Policy | Latest definition | Per-row helper calls |
|-------|--------|-------------------|----------------------|
| transactions | `transactions_admin_all` (PERMISSIVE, ALL) `USING (is_admin())` | `20260320100100_add_rls_policies.sql:104` | `is_admin()` |
| transactions | `transactions_select_non_deleted` (PERMISSIVE) | `20261204180000_enforce_read_visibility.sql:287-292` | `can_read_group(accounting_group_id)` |
| transactions | `visibility_transactions_select` (RESTRICTIVE, CASE on tier7) | `20261204180000_enforce_read_visibility.sql:293-301` | `can_read_group(accounting_group_id)` |
| transactions | `temp_password_gate_transactions` (RESTRICTIVE, ALL) | `20261204120000_temp_password_gate.sql:95` | none (already wrapped) |
| subsidy_items | `subsidy_items_admin_all` (PERMISSIVE, ALL) `USING (is_admin())` | `20260320100100_add_rls_policies.sql:148` | `is_admin()` |
| subsidy_items | `subsidy_items_select_non_deleted` | `20261204180000_enforce_read_visibility.sql:311-317` | `can_read_group`, `is_accounting_or_admin()` |
| subsidy_items | `visibility_subsidy_items_select` (RESTRICTIVE) | `20261204180000_enforce_read_visibility.sql:318-327` | `can_read_group`, `is_accounting_or_admin()` |
| subsidy_item_links | `subsidy_item_links_select_visible` `EXISTS(transactions t WHERE t.id = transaction_id) OR EXISTS(subsidy_items si WHERE si.id = subsidy_item_id)` | `20261208100000_subsidy_pr4_link_foundation.sql:85-90` | inherits both tables' RLS |
| subsidy_item_links | `visibility_subsidy_item_links_select`, `temp_password_gate_subsidy_item_links` | same file `:91-97` | none |
| accounting_groups | `accounting_groups_select_visible` / `visibility_accounting_groups_select` | `20261204180000_enforce_read_visibility.sql:370-375` | `can_read_group(id)`, `can_read_own_group_metadata(id)`. One row on the ledger read; the group list costs about 73 ms. **Out of scope** (see Recommendations) |
| budgets | `budgets_select_authenticated` / `visibility_budgets_select` | `20261204180000_enforce_read_visibility.sql:384-387` | one row, out of scope |
| profiles, financial_accounts | already wrapped, or by id with few rows | — | not material |

`transactions.accounting_group_id` and `subsidy_items.accounting_group_id` are
`NOT NULL`. `accounting_groups.type` is nullable (NULL means legacy-open), and
20261214100000 adds `CHECK (type IN ('general','team','club'))`, which NULL
passes.

## Design

### 1. `public.readable_group_ids()` (new)

This is the set form of `can_read_group`, evaluated once per statement. The
body is the body of `can_read_group` with `p_group_id` replaced by `g.id`,
aggregated over `accounting_groups`:

```sql
-- Set form of public.can_read_group(uuid): for every accounting_groups.id,
--   id = ANY(public.readable_group_ids())  <=>  public.can_read_group(id).
-- Policies compare against it through an InitPlan, so it runs once per
-- statement instead of once per row. Change both functions together;
-- supabase/tests/database/ledger_read_rls.test.sql enforces the parity.
CREATE OR REPLACE FUNCTION public.readable_group_ids()
RETURNS uuid[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = ''
AS $function$
  SELECT COALESCE(array_agg(g.id), ARRAY[]::uuid[])
  FROM public.accounting_groups AS g
  WHERE (SELECT public.is_active_member())
    AND CASE
      WHEN (SELECT public.is_officer_reader()) THEN true
      WHEN g.type = 'club' THEN false
      WHEN g.type = 'general' OR g.type IS NULL THEN true
      ELSE EXISTS (
        SELECT 1
        FROM public.user_roles AS ur
        JOIN public.roles AS r ON r.id = ur.role_id
        WHERE ur.user_id = (SELECT auth.uid())
          AND r.accounting_group_id = g.id
      )
    END;
$function$;
ALTER FUNCTION public.readable_group_ids() OWNER TO postgres;
REVOKE ALL ON FUNCTION public.readable_group_ids() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.readable_group_ids() TO authenticated;
```

Why the inlined body and not `WHERE public.can_read_group(g.id)`. That variant
is equivalent by construction, but it calls the definer function once per group
(20 groups locally): the transaction read took 46 ms and the link read 138 ms,
against 6 ms and 36 ms for the inlined body. Parity is enforced by a test
(section "Equivalence proof plan").

Why `public` and not `private`. It follows the other visibility helpers
(`can_read_group` is public and callable through `/rpc`). The result reveals
only group IDs the caller may already read through `accounting_groups`, and that
policy's visible set is a superset (`can_read_group OR
can_read_own_group_metadata`). The one cost is a regenerated
`lib/database.types.ts`.

Why `uuid[]` and not `SETOF uuid`. `x = ANY ((SELECT f())::uuid[])` is a
scalar InitPlan, and the planner can still use it as an index condition. Note
the **`::uuid[]` cast is required**: `= ANY ((SELECT f()))` parses as an
ANY-*subquery* and fails with `operator does not exist: uuid = uuid[]`. This
was verified.

### 2. Policy rewrite (DROP POLICY IF EXISTS + CREATE POLICY, same names, roles, commands)

Each predicate is the old one with only these substitutions:
`can_read_group(accounting_group_id)` →
`accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])`,
`is_admin()` → `(SELECT public.is_admin())`, and
`is_accounting_or_admin()` → `(SELECT public.is_accounting_or_admin())`.

```sql
DROP POLICY IF EXISTS transactions_admin_all ON public.transactions;
CREATE POLICY transactions_admin_all ON public.transactions
  FOR ALL TO authenticated USING ((SELECT public.is_admin()));

DROP POLICY IF EXISTS transactions_select_non_deleted ON public.transactions;
CREATE POLICY transactions_select_non_deleted ON public.transactions
  FOR SELECT TO authenticated
  USING (deleted_at IS NULL AND (
    created_by = (SELECT auth.uid())
    OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
  ));

DROP POLICY IF EXISTS visibility_transactions_select ON public.transactions;
CREATE POLICY visibility_transactions_select ON public.transactions
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (CASE WHEN (SELECT public.is_tier7()) THEN
    deleted_at IS NULL AND created_by = (SELECT auth.uid())
  ELSE (SELECT public.is_active_member()) AND (
    (SELECT public.is_admin()) OR (deleted_at IS NULL AND (
      created_by = (SELECT auth.uid())
      OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
    ))
  ) END);

DROP POLICY IF EXISTS subsidy_items_admin_all ON public.subsidy_items;
CREATE POLICY subsidy_items_admin_all ON public.subsidy_items
  FOR ALL TO authenticated USING ((SELECT public.is_admin()));

DROP POLICY IF EXISTS subsidy_items_select_non_deleted ON public.subsidy_items;
CREATE POLICY subsidy_items_select_non_deleted ON public.subsidy_items
  FOR SELECT TO authenticated
  USING (deleted_at IS NULL AND (
    applicant_id = (SELECT auth.uid())
    OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
    OR (SELECT public.is_accounting_or_admin())
  ));

DROP POLICY IF EXISTS visibility_subsidy_items_select ON public.subsidy_items;
CREATE POLICY visibility_subsidy_items_select ON public.subsidy_items
  AS RESTRICTIVE FOR SELECT TO authenticated
  USING (CASE WHEN (SELECT public.is_tier7()) THEN
    deleted_at IS NULL AND applicant_id = (SELECT auth.uid())
  ELSE (SELECT public.is_active_member()) AND (
    (SELECT public.is_admin()) OR (deleted_at IS NULL AND (
      applicant_id = (SELECT auth.uid())
      OR accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])
      OR (SELECT public.is_accounting_or_admin())
    ))
  ) END);
```

These stay untouched: `can_read_group` itself (still used by `accounting_groups`,
`budgets`, `get_budget_usage`, `private.subsidy_purchase_*_visible` and the
write paths), the `subsidy_item_links` policies (they become cheap
automatically), every INSERT/UPDATE/DELETE policy, the
`temp_password_gate_*` policies, grants, and `v_ledger_transactions` (security
invoker, inherits the policies).

Why the semantics are identical (argument for the reviewer):

1. **Set identity.** `can_read_group(p) = A ∧ ∃g (g.id = p ∧ C(g, p))`, where
   A = `is_active_member()` and C is the CASE expression. Inside C, `p` appears
   only as `r.accounting_group_id = p_group_id`, and `g.id = p` holds there, so
   C(g, p) = C(g, g.id). `id` is the primary key, so
   `{p | can_read_group(p)} = {g.id | A ∧ C(g, g.id)} = readable_group_ids()`.
2. **NULL.** The group columns are NOT NULL. Even if one were NULL,
   `NULL = ANY(arr)` gives NULL where `can_read_group(NULL)` gives false. Both
   predicates use the value only under AND/OR, never under NOT, and a policy
   denies on NULL as on false, so the row outcome is the same. An empty array
   (`COALESCE`) gives false.
3. **Evaluation time.** All helpers are STABLE and read the statement snapshot
   plus the JWT GUCs. Per-row and once-per-statement evaluation therefore return
   the same value within one statement. Each statement, including each execution
   of a cached plan inside plpgsql, re-evaluates its InitPlans.
4. **`(SELECT is_admin())`, `(SELECT is_accounting_or_admin())`.** These take no
   row argument, so wrapping them changes only how often they run. For
   `*_admin_all` (FOR ALL, no WITH CHECK) the implicit WITH CHECK is the same
   wrapped expression. One statement cannot change its own snapshot, so a
   multi-row write gets the same result.
5. **Definer context.** Same owner (postgres, BYPASSRLS), same
   `search_path = ''`, and `auth.uid()` still reads the caller's claims. This is
   exactly the existing helpers' pattern.

### 3. `subsidy_item_links` read (`lib/ledger-data.ts:35-60`): no change

Options measured as memberB on the team group (167 matching links out of 192),
after the policy change, with 3 rolled-back runs:

| Shape | before | after |
|-------|--------|-------|
| current PostgREST (`transactions!inner` + `subsidy_items` embed) | 1438-1923 ms | 27-39 ms |
| `.in("transaction_id", <488 ids>)` | 1127-1251 ms | 8-12 ms |
| `EXISTS (transactions … group/FY)` (RPC or view) | 1465-1983 ms | 17-18 ms |

Decision: **keep the current query**. All of the 1-2 s came from the policies of
the joined tables. The `EXISTS` subqueries in the link policy now run as one
hashed SubPlan each (one pass over the visible transactions / items) instead
of per-row definer calls. The alternatives save at most about 25 ms and each has
a cost:

- An id-filter makes the links read wait for the transaction read, so it loses
  the `Promise.all` parallelism. It would also need URL chunking: 1000 UUIDs is
  about 37 KB in a GET.
- An RPC or view adds API surface and must re-implement the #78/#90 paging and
  fail-closed behaviour.

Paging (`PAGE_SIZE = 1000`, `order(id)` + `range`) is therefore untouched.

What remains: the link read still scales with *all visible* transactions and
links (a hashed SubPlan over them), not with the group. At about 1330
transactions and 192 links this costs 7-49 ms. If the data reaches tens of
thousands of rows, revisit with the `.in("transaction_id", …)` form.

### 4. Indexes: none needed

The existing indexes already cover every rewritten predicate:
`idx_transactions_accounting_group`, `idx_subsidy_items_accounting_group`,
`subsidy_item_links_transaction_id_idx`, the `subsidy_item_links (subsidy_item_id, transaction_id)` unique index,
`idx_user_roles_user`, and the `roles`/`accounting_groups` PKs. After the fix the
team read uses a seq scan of `transactions` (1330 rows), which costs about
1 ms. Almost all of the remaining 6-12 ms is the 6-8 InitPlan helper calls
(about 1 ms each). A composite `(accounting_group_id, fiscal_year_id) WHERE
deleted_at IS NULL` index would save under 1 ms at current sizes, so it is not
proposed.

## Equivalence proof plan

1. **Existing pgTAP files (must stay green, unchanged).**
   `read_visibility.test.sql` (admin, 会計, 部長, 副部長, linked member, unlinked
   team, removed member, general member, former member, Tier 7 variants,
   Tier 7 + admin/会計/linked role, pending password, anon),
   `club_ledger_readonly.test.sql` (部長/副部長 read-only club ledger),
   `subsidy_links_rls.test.sql`, `temp_password_gate.test.sql`,
   `accounting_role_split.test.sql`, `soft_delete_member.test.sql`,
   `receipt_read_visibility.test.sql`, `definer_search_path.test.sql` (catches a
   definer function without `search_path`), `transaction_write_permissions`,
   `transaction_wallet_permissions`, `subsidy_applicant_writes`,
   `subsidy_budget_usage_dual_mode`, `wallet_balances`.
2. **New `supabase/tests/database/ledger_read_rls.test.sql`.**
   - Function contract: `prosecdef`, `provolatile = 's'`,
     `proconfig = {search_path=""}`, owner `postgres`, no EXECUTE for `anon`,
     EXECUTE for `authenticated`.
   - **Parity** (guards against future drift between the two functions). The
     fixture has groups of type club, general, NULL, a team the persona is linked
     to, and a team it is not linked to. Personas: admin, 会計, 部長, 副部長,
     team leader (role mapped to the group), team member, member of another
     team, active member with no roles, soft-deleted profile, Tier 7 (仮部員),
     Tier 7 + admin, `must_change_password` member and admin, unknown uid, and
     no claims. For each persona:
     `SELECT is((SELECT count(*) FROM public.accounting_groups g WHERE public.can_read_group(g.id) IS DISTINCT FROM (g.id = ANY (public.readable_group_ids()))), 0::bigint, '<persona>: readable_group_ids matches can_read_group')`.
   - **Row-level differential against the old formula.** As postgres (which
     bypasses RLS) with the persona's claims, store into a temp table the ids
     of `transactions` / `subsidy_items` / `subsidy_item_links` that satisfy the
     *old* policy expressions, written out literally with `can_read_group(...)`
     and unwrapped helpers. Then `SET LOCAL ROLE authenticated` and assert
     `results_eq` against `SELECT id FROM public.<table> ORDER BY id`. The
     fixture rows cover: own row in an unreadable group, soft-deleted rows,
     a past fiscal year, and each group type.
   - **Shape guard.** `pg_policies.qual` of the 4 SELECT policies contains
     `readable_group_ids` and does not contain `can_read_group(`. The
     `*_admin_all` qual equals `( SELECT is_admin() AS is_admin)`.
3. **Live-data differential (already done for this design; repeat in review).**
   In one `REPEATABLE READ` transaction on the local DB, record each persona's
   visible id-set hash for `transactions`, `subsidy_items`,
   `subsidy_item_links` and `v_ledger_transactions`, apply the DDL, record
   again, then `ROLLBACK`. Result: 35 profiles + 1 unknown uid, each with
   `must_change_password` false and true (70 combinations, 8 distinct
   visibility profiles), **0 mismatches**.

## Migration

- File: `supabase/migrations/20261215100000_<issue>_ledger_read_rls.sql`.
  The newest on origin/develop is `20261214100000_issue86_accounting_group_type.sql`
  (verified with `git ls-tree origin/develop`). Re-check with
  `scripts/ci/check-migrations.sh origin/develop` right before merging, because
  parallel sessions add migrations.
- Body: `BEGIN;` + the section 1 function + the section 2 policies + `COMMIT;`.
  Use the header comment style of `20261212100000_issue85_transaction_amount_abs.sql`
  and explain *why* (per-row definer calls). Add
  `COMMENT ON FUNCTION public.readable_group_ids() IS 'Set form of can_read_group(uuid); keep both in sync (ledger_read_rls.test.sql).'`.
- Idempotent: `CREATE OR REPLACE FUNCTION`, `DROP POLICY IF EXISTS` before each
  `CREATE POLICY`. Existing grants stay unchanged; the only new grant is on the
  new function.
- Lock: `ACCESS EXCLUSIVE` on `transactions` and `subsidy_items` for the length
  of the DDL (milliseconds). Inside one transaction there is no window without a
  policy.
- Types: `lib/database.types.ts` gains `readable_group_ids` under `Functions`.
  Regenerate with the pinned CLI (`npx supabase@2.120.0 gen types typescript
  --local > lib/database.types.ts`). CI step `db` diffs it.
- Deploy: the CI `deploy-db` job (`supabase db push`) after app/db/e2e pass,
  staging then production. **Production needs the user's approval in the
  Production environment.** It is code-compatible in both directions, because
  the app does not call the new function.
- Rollback (forward-fix migration): re-create the 6 policies with their previous
  text (`20261204180000_enforce_read_visibility.sql:287-327`,
  `20260320100100_add_rls_policies.sql:104-107,148-151`), then
  `DROP FUNCTION IF EXISTS public.readable_group_ids();`. Drop the function after
  the policies, because the policies depend on it.

## Measurements (local, rolled back, DB-side `EXPLAIN ANALYZE` execution time)

Setup: local Supabase (69 of 71 migrations applied), team group `E2E Team`
(1247 rows, 489 live, FY2026), 1330 transactions, 633 subsidy_items, 192 links
in total. Personas use `request.jwt.claims` plus `SET LOCAL ROLE
authenticated`. Queries replay the PostgREST SQL taken from
`pg_stat_statements` with literals. The DDL was applied inside `BEGIN … ROLLBACK`
(`lock_timeout` 3 s); nothing was committed. Each figure is the median of 3
runs. The machine was under load, so variance is high.

Team group (`E2E Team`, FY2026):

| Persona | transactions | links | legacy items | confirmed totals |
|---------|-------------:|------:|-------------:|-----------------:|
| admin | 517 → 9 | 1148 → 25 | 49 → 3 | 247 → 9 |
| 会計 (E2E Accounting) | 690 → 12 | 1290 → 49 | 90 → 6 | 603 → 15 |
| 部長 (E2E President) | 1519 → 6 | 1915 → 18 | 75 → 3 | 1074 → 11 |
| leader (E2E Leader) | 3434 → 11 | 6455 → 19 | 92 → 4 | 671 → 12 |
| member (E2E Member B) | 794 → 6 | 1528 → 36 | 74 → 4 | 585 → 12 |
| general, not in team (0 rows) | 407 → 2 | 924 → 7 | 158 → 2 | 385 → 7 |
| Tier 7 (own rows only) | 1 → 6 | 1 → 18 | 0.4 → 3 | 1 → 4 |

Other groups: 部長 on the club group transactions 62 → 15, links 1370 → 21. General
member on the open group transactions 59 → 14, links 968 → 10.

Variant comparison (memberB, team group): readable set defined through
`can_read_group(g.id)` gave transactions 46 ms / links 138 ms. The inlined body
(chosen) gave 6 ms / 36 ms. Before either change: 794 ms / 1528 ms.

Regression note: Tier 7 rises from about 1 ms to 4-18 ms. Their restrictive
CASE already skipped the per-row call, and now they pay the fixed InitPlan and
hashed-SubPlan cost. The absolute numbers are negligible.

Validity: all 48 pgTAP files were run base vs rewrite (rewrite injected after
`BEGIN;`, rolled back). The results are identical for every file. The
pre-existing local failures (`accounting_group_type`, `fiscal_year_heartbeat`:
unapplied migrations; `password_reset_audit`, `privileged_mutation_rpcs`,
`subsidy_conversion_rpc` #245, `subsidy_links_schema` #8: polluted E2E data) are
identical in both runs and do not occur on a fresh CI DB.

End-to-end PostgREST timing was not measured, because that would require
committing the DDL. The DB-side numbers above are the dominant term (see the
research doc).

## Implementation steps for Sonnet

Work in a fresh worktree from `origin/develop`. Do not touch
`../musenken-finance-app-issue-245`.

1. Create `supabase/migrations/20261215100000_<issue>_ledger_read_rls.sql` with
   exactly the SQL from Design sections 1-2 (plus the header comment, the
   `COMMENT ON FUNCTION`, and `BEGIN;`/`COMMIT;`). Change nothing else in any
   policy predicate.
2. Create `supabase/tests/database/ledger_read_rls.test.sql` as specified in
   "Equivalence proof plan" item 2. Use fixture UUID prefixes not used by other
   tests (check with `grep -r "<prefix>" supabase/tests`), and
   `BEGIN; … SELECT * FROM finish(); ROLLBACK;` like the other files. Use
   `plan(n)` with the exact count.
3. Apply locally and regenerate types. This **commits schema to the shared
   local DB, so get the orchestrator's OK first.** It also applies the 2 pending
   develop migrations: `npx supabase migration up --local`, then
   `npx supabase@2.120.0 gen types typescript --local > lib/database.types.ts`.
   The only expected diff is the `readable_group_ids` entry.
4. Do not change `lib/ledger-data.ts`.

Acceptance commands:

```bash
scripts/ci/check-migrations.sh origin/develop
npx supabase db lint --local --fail-on error --level error
npx supabase test db --local          # or per file: psql "$DB_URL" -f supabase/tests/database/<f>.test.sql
#   must pass: ledger_read_rls, read_visibility, club_ledger_readonly, subsidy_links_rls,
#   temp_password_gate, accounting_role_split, soft_delete_member, receipt_read_visibility,
#   definer_search_path, transaction_write_permissions, transaction_wallet_permissions
git diff --stat origin/develop -- lib/database.types.ts   # only readable_group_ids added
npm run lint && npm run typecheck && npm test
# latency check (read-only): EXPLAIN ANALYZE the transactions query as E2E Member B on E2E Team -> < 50 ms
```

Then run `npx playwright test e2e/permissions.spec.ts --repeat-each=5
--retries=0` (#245 acceptance) on a build of the branch.

## Risks / reviewer checklist

- **Security regression (highest impact).** Diff each new policy against the
  previous text token by token. The only allowed substitutions are the three in
  Design section 2. Check that roles (`TO authenticated`), command (`FOR
  SELECT` / `FOR ALL`) and `AS RESTRICTIVE` are unchanged for all 6 policies
  (`SELECT policyname, permissive, roles, cmd FROM pg_policies …` before and
  after).
- **Parity drift.** `readable_group_ids` duplicates the CASE of `can_read_group`.
  The new parity test must cover every CASE branch (officer, club, general,
  NULL, linked team, unlinked team) and the inactive / Tier 7 / pending
  gates. A future change to one function without the other must fail CI.
- **`= ANY ((SELECT …))` without `::uuid[]`** is a different construct and does
  not compile. If someone "simplifies" it to `IN (SELECT unnest(...))` it still
  works, but check the plan stays an InitPlan or hashed SubPlan.
- **Definer hardening.** `search_path = ''`, owner postgres, REVOKE from
  PUBLIC/anon. `definer_search_path.test.sql` asserts the first property
  globally.
- **Plan instability.** PostgREST prepared statements switch to generic plans
  after 5 runs. InitPlans and hashed SubPlans are plan-shape independent, so
  this was checked: no per-row definer call remains in any plan above. The
  reviewer should `EXPLAIN` the 4 ledger queries as one non-officer persona and
  confirm that no `can_read_group` appears below a `Seq/Index Scan` filter.
- **Realtime.** `postgres_changes` authorizes each change by running the
  table's SELECT policies as the subscriber (same policies, single row), so
  the rewrite applies there unchanged and is cheaper. Pre-existing finding: on
  the local DB the `supabase_realtime` publication has **no tables**, and no
  migration adds `transactions`. The subscriptions at
  `components/ledger-view.tsx:226-241` and
  `components/ledger/use-club-wallet-balances-realtime.ts:61-67` therefore never
  fire locally. Whether production's publication was edited in the dashboard is
  unknown, and remote DBs were not queried.
- **Write paths.** `*_admin_all` is FOR ALL. Wrapping `is_admin()` changes only
  how often it is evaluated. `transaction_write_permissions`,
  `transaction_db_guards`, `subsidy_*_write_guards` and `privileged_mutation_rpcs`
  must stay green.
- **Lock at deploy.** A brief ACCESS EXCLUSIVE lock on two tables. Traffic is
  small, so a normal `db push` is fine.

## Open questions for the user

1. Issue tracking: open a **new issue**, or fold this into #79? Recommendation:
   new issue (see Recommendations).
2. Production deploy of the migration through `deploy-db` needs your approval
   in the Production environment. Is shipping it right after the #245 PR OK?
3. Step 3 commits the migration (and the 2 pending develop migrations) to the
   shared local Supabase DB. Is that OK while other sessions use it?
4. (Not blocking.) Should production's `supabase_realtime` publication include
   `transactions`? Today the ledger's realtime refresh is probably inert
   everywhere. This can be checked read-only in the dashboard and would be a
   separate issue.

No semantic edge case needs a decision: the rewrite keeps every existing rule,
including legacy NULL-type groups being open and admin reading soft-deleted rows.

## Recommendations

- **New issue, linked to #79.** #79 ("Speed Insights と RLS の評価を最適化する",
  low priority) is about measurement (Speed Insights) and Advisor
  `auth_rls_initplan` hygiene. Its only cited evidence is
  `20261022150000_club_ledger_readonly_for_bucho.sql:21-27`, which is
  **stale**: 20261204180000 replaced that policy. This work is a targeted,
  security-sensitive restructure with its own acceptance criteria (latency,
  parity tests) and a concrete trigger (#245 flake, statement timeouts). Mention
  in #79 that the transactions/subsidy_items RLS part is covered by the new
  issue. #79 keeps Speed Insights and the remaining hygiene: the
  `accounting_groups` / `budgets` policies (group list about 73 ms mean), the
  unwrapped helpers in UPDATE/DELETE policies, and the per-row `can_read_group`
  inside `get_budget_usage` and `private.subsidy_purchase_*_visible`.
