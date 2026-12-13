# Review: Issue #252 ledger read RLS (commit 34aafe3)

Date: 2026-12-13. Reviewer: general-purpose-opus (independent security + correctness review).
Worktree: `/home/yuulis/musenken-finance-app-issue-252`, branch `perf/issue-252-ledger-read-rls`, base `origin/develop` e11db19.
Files: `supabase/migrations/20261215100000_issue252_ledger_read_rls.sql` (M), `supabase/tests/database/ledger_read_rls.test.sql` (T), `lib/database.types.ts`.

## Verdict: fix-first (one mechanical CI fix), then ship

The SQL is semantically equivalent to the previous policies and safe. The one blocker is the
hand-written `lib/database.types.ts` entry. It will almost certainly fail CI's
"Check generated types drift" step (`.github/workflows/ci.yml:73`).

## Must-fix

### MF-1 `lib/database.types.ts:547` emits `string[]`; the pinned generator emits `(string)[]`

- The hand-added entry is `{ Args: Record<PropertyKey, never>; Returns: string[]`.
- The local CLI's generator is `@supabase/postgrest-typegen` 0.4.0 inside `postgres-meta:v0.100.0`.
  Its function return path (`getFunctionReturnType`, "Case 3: returns base/array/composite/enum type")
  calls `pgTypeToTsType(type.name)`. For `_uuid` that returns `` `(${...})[]` `` = `(string)[]`
  (`dist/generation/typescript.js:821-822`).
- The committed file already shows this spelling for every uuid[]/text[] value that goes through the same lookup:
  the arg `"p_role_ids": (string)[]` (`lib/database.types.ts:577`; the SQL type is `uuid[]`,
  `20261204160000_authenticated_privileged_mutations.sql:94`) and the column `"receipt_paths": (string)[]` (`:192`).
  So `_uuid` is in `typesById`, and the return type will come out the same way.
- The local DB has not applied the migration (latest applied is 20261212100000), so the entry was never generated.
- Fix: change line 547 to `{ Args: Record<PropertyKey, never>; Returns: (string)[]`. A better fix is to regenerate with
  `npx supabase@2.120.0 gen types typescript --local` after the migration is applied. That needs the
  orchestrator's OK because it commits schema to the shared local DB.
- Confidence: high. This is source inspection; it was not observed in a CI run.

## Should-fix

None blocking. Every item below is optional.

## Nits

- N-1 No `lock_timeout` (M:29). The `DROP/CREATE POLICY` pair takes ACCESS EXCLUSIVE on `transactions`, then on
  `subsidy_items`, until COMMIT. If one long reader is in front, every new ledger read queues behind the migration.
  Adding `SET LOCAL lock_timeout = '5s';` after `BEGIN;` makes the deploy fail fast and retryable. No other migration
  in the repo sets it, and production traffic is small, so this is optional.
- N-2 Drift guard on the other side. M:59-60 comments `readable_group_ids`, but `can_read_group` carries no note.
  A future editor copying `can_read_group` from `20261204180000_enforce_read_visibility.sql:45` will not see the coupling.
  Fix: `COMMENT ON FUNCTION public.can_read_group(uuid) IS 'Set form: readable_group_ids(); keep both in sync (ledger_read_rls.test.sql).';`
  The comment survives `CREATE OR REPLACE`. The parity test (T:281 …) still catches drift on every branch the fixture exercises.
- N-3 Weak shape guard (T:457). It only checks for `readable_group_ids` present and `can_read_group(` absent.
  Mutants that drop redundant conjuncts survive the whole file, for example `deleted_at IS NULL` in the permissive
  `transactions_select_non_deleted`, `OR is_accounting_or_admin()` in the restrictive `visibility_subsidy_items_select`,
  or `created_by = auth.uid()` in the Tier 7 branch. That is correct today, because they are equivalent under the current
  helpers, but defense-in-depth could be removed silently. Optional fix: pin the full normalised `qual` text of the
  4 SELECT policies, as T:458-459 already does for `*_admin_all`.
- N-4 Only transactions are anchored by cardinality (T:283 etc.). For `subsidy_items` and links, only the oracle-vs-actual
  equality is checked, so a vacuous oracle would pass. Low risk, because the same oracle style is anchored for transactions.
- N-5 `docs/manual/project-status/features.md:93` still says the transactions SELECT uses `can_read_group()`.
  It is still true in meaning; optionally mention `readable_group_ids()`.
- N-6 The migration timestamp 20261215100000 is two days in the future. Parallel sessions must pick a later one
  (memory: migration-timestamp-order). Note this in the PR.
- N-7 No rollback file. The recipe is in `.claude/docs/plans/ledger-read-latency.md` "Migration / Rollback";
  copy it into the PR body.

## Verified-OK (with evidence)

### 1. Policy equivalence (M:62-110 vs the latest previous definitions)
- Latest previous definitions (grep across all migrations for CREATE/DROP/ALTER POLICY, including dynamic DO blocks: none):
  `transactions_admin_all` / `subsidy_items_admin_all` = `20260320100100_add_rls_policies.sql:104-107,148-151`
  (`FOR ALL TO authenticated USING (is_admin())`); `transactions_select_non_deleted`, `visibility_transactions_select`,
  `subsidy_items_select_non_deleted`, `visibility_subsidy_items_select` = `20261204180000_enforce_read_visibility.sql:287-327`.
  These match the local `pg_policies`.
- Token diff: the only changes are `public.can_read_group(accounting_group_id)` → `accounting_group_id = ANY ((SELECT public.readable_group_ids())::uuid[])`,
  `is_admin()` → `(SELECT public.is_admin())`, and `is_accounting_or_admin()` → `(SELECT public.is_accounting_or_admin())`.
  Kind, command, roles, the CASE on Tier 7, `deleted_at` handling and admin deleted-row access are all unchanged.
  T:460-474 asserts kind, command and roles.
- No helper used here is redefined after 20261204180000. The latest `password_change_pending` is 20261204120000:51.
- Personas covered by row-level differential tests: admin, 会計, 部長, 副部長, team A, team B, both teams, no roles,
  soft-deleted member, soft-deleted admin, Tier 7, Tier 7+admin, pending-password member/admin, unknown uid, no claims.
  Group types covered: general, NULL, team ×2, club. Rows include deleted rows, a past FY (2098), and links reachable
  only through the item side or only through the transaction side.
- anon: the policies stay `TO authenticated`; anon has no policy on either table, so it reads zero rows before and after.
- `FOR ALL` without WITH CHECK: the implicit WITH CHECK is the wrapped expression. It is row-independent and STABLE,
  so write semantics are unchanged.

### 2. `readable_group_ids()` vs `can_read_group(uuid)`
- The body (M:40-54) is the `can_read_group` body (`20261204180000:45-66`) with `p_group_id` replaced by `g.id`.
  `g.id` is the PK, so `{p | can_read_group(p)} = readable_group_ids()`. COALESCE guarantees a non-NULL array.
- SECURITY DEFINER: `auth.uid()` and `password_change_pending()` read the session GUC `request.jwt.claims`, which
  definer does not change. Owner `postgres` has `rolbypassrls = t`, and the tables are owned by postgres without FORCE RLS,
  so this matches the existing helpers. `search_path = ''` is set and every relation and function is schema-qualified.
- ACL after applying the migration (rolled back): `{postgres=X, authenticated=X, service_role=X}`. This is identical to
  `can_read_group` and `is_admin`. anon and PUBLIC have no EXECUTE (T:169-171).
- RPC exposure: `/rpc/readable_group_ids` returns a subset of the ids the caller already reads through
  `accounting_groups` (`accounting_groups_select_visible` and `visibility_accounting_groups_select` both include
  `can_read_group(id)`, and `authenticated` has SELECT on `id`). `can_read_group(uuid)` is already callable by RPC.
  Pending-password, Tier 7 and inactive callers get `{}`. No new information leaks.
- STABLE is correct: the function reads tables plus GUCs and performs no writes.

### 3. Dependents
- No other policy, test, script or app code references the 6 policy names or the new function (grep).
  The only policies that re-enter these tables are on `subsidy_item_links`.
- `v_ledger_transactions` has `security_invoker=on`, so it inherits the new policies.
- SECURITY DEFINER RPCs run as postgres and bypass RLS, so they are unaffected. Invoker functions that read the tables
  (`get_wallet_balances`, `get_subsidy_conversion_inventory`, `private.subsidy_purchase_*`, …) see the same row sets.
- Realtime: the local `supabase_realtime` publication has no tables (already a known pre-existing finding).
  The check runs as `authenticated`, which has EXECUTE.
- Plan (rolled back, persona E2E Member B, E2E Team): the transactions and links queries show only InitPlans and
  hashed SubPlans. No per-row `can_read_group` remains.

### 4. Tests
- `plan(111)` is exact: 1 lives_ok + 9 contract + 1 fixture + 16×6 persona + 4 shape = 111.
- Run against local DB + 20261214100000 + 20261215100000 inside BEGIN…ROLLBACK: **111/111 ok**.
- Mutation run (each mutant migration plus the test, rolled back). These were killed:
  - NULL-type branch dropped (14 fail)
  - is_active_member gate dropped (16)
  - club opened (19)
  - officer branch removed (15)
  - team membership not tied to the group (11)
  - RESTRICTIVE dropped (5)
  - restrictive active gate dropped (3)
  - `admin_all` → true (1)

  The survivors are the semantically equivalent ones listed in N-3.
- Fixture prefixes d71–d77 are unique in `supabase/tests` and `seed.sql`. Student numbers `99770001…` (8 digits) do not
  collide with `receipt_read_visibility` `9977001…` (7 digits). Each file rolls back anyway.
  The test parks the seeded club group to satisfy `accounting_groups_single_club` (20261214100000:22).
- Full suite, 48 other files, run both with and without M (20261214 applied in both): **0 differences**.
  The pre-existing local failures are identical in both runs: fiscal_year_heartbeat (20261213 not applied),
  password_reset_audit, privileged_mutation_rpcs, subsidy_conversion_rpc, and subsidy_links_schema (polluted local data).

### 5. Migration mechanics
- `git fetch`: the newest migration on origin/develop and every remote branch is still 20261214100000.
  `check-migrations.sh origin/develop` (committed LF copy) passed. The worktree copy has CRLF from local `core.autocrlf=true`;
  the index is LF.
- The migration is idempotent (`CREATE OR REPLACE`, `DROP POLICY IF EXISTS`) and wrapped in a single BEGIN/COMMIT
  (repo precedent), so no request ever sees a table without a policy.
- Locks: ACCESS EXCLUSIVE on `transactions`, then `subsidy_items`, for milliseconds; acceptable (see N-1).
  A deadlock against an RPC that locks the tables in the opposite order would abort one side, and the migration
  is transactional and retryable.

### 6. Types
- Placement (alphabetical, between `rate_limit_hit` and `receipt_reference_name`) and the `Record<PropertyKey, never>`
  Args match the other no-arg functions (`is_admin`, `is_tier7`, …). The only mismatch is the return spelling (MF-1).

## Not done / limits
- CI types drift was not executed: generating types requires a committed schema. MF-1 is a prediction from the generator source.
- No end-to-end PostgREST or Playwright run, no remote DB queries, and production's Realtime publication was not checked.
