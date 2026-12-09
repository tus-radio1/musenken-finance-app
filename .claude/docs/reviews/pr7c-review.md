# PR7 stage 7c review — commit c5fc87e (`git diff cc153ad c5fc87e`)

Reviewer: general-purpose-opus (static review; no DB, build or e2e run).
Spec: `.claude/docs/plans/subsidy-pr7-spec.md` §9, §10, §11.1.

## Verdict

**Ship.** No blockers. One should-level assertion gap (fix cheaply before merge or
in a follow-up; it does not open a write path today) and four nits.

## Findings

### Blocker

None.

### Should

**S1. The link "no API write" post-condition and its pgTAP twin miss column-level
grants and permissive `FOR ALL` policies.**
- Evidence: `supabase/migrations/20261208190000_subsidy_pr7_grant_write_guards.sql:144-162`
  checks only table-level `pg_class.relacl` and `pg_policies.cmd IN ('INSERT','UPDATE','DELETE')`;
  `supabase/tests/database/subsidy_grant_write_guards.test.sql:263-274` uses
  `has_table_privilege` and the same `cmd` list. A `GRANT UPDATE (allocated_amount)`
  (stored in `pg_attribute.attacl`) plus a permissive `FOR ALL` policy would open a
  link write path and pass both checks. Spec §9 asks to *assert* links keep no API
  write privilege/policy.
- Current state is safe: PR4 `20261208100000_subsidy_pr4_link_foundation.sql:76-97`
  grants only `SELECT`, and the only `FOR ALL` policy (`temp_password_gate_subsidy_item_links`)
  is RESTRICTIVE.
- Fix: in the migration DO block add a column-ACL probe
  (`pg_attribute.attacl` via `aclexplode` for `attrelid='public.subsidy_item_links'::regclass`
  with the same grantee/privilege filter) and change the policy predicate to
  `p.cmd IN ('ALL','INSERT','UPDATE','DELETE') AND p.permissive = 'PERMISSIVE'`.
  In the test use `has_any_column_privilege(role,'public.subsidy_item_links','INSERT'|'UPDATE')`
  alongside `has_table_privilege(...,'DELETE'|'TRUNCATE')`, and the same policy predicate.
  Both still evaluate clean on the current schema.

### Nit

**N1. `updated_at` is caller-controllable on grant rows.**
`...grant_write_guards.sql:10-15,100-101` excludes `updated_at` as "database-generated",
but no trigger sets `transactions.updated_at` (no `NEW.updated_at` assignment in any
migration), so a Data API caller can write any value. Matches the spec allowlist text
and the PR5c precedent (`20261208150000_subsidy_pr5_purchase_write_guards.sql:41-43`);
the app never reads `transactions.updated_at`. Fix (optional): correct the comment to
"caller-settable, not business data", or have the guard set `NEW.updated_at := now()`
for API callers.

**N2. Duplicate helper.** `private.transaction_has_any_grant_link`
(`...grant_write_guards.sql:50-63`) has the same body as 7a
`private.subsidy_grant_has_link` (`20261208180000_subsidy_pr7_grants.sql:70-80`). Keeping
the 7a helper's ACL closed is a defensible reason; add a one-line comment saying so, or
reuse the 7a helper with an EXECUTE grant.

**N3. N1 app lookup-failure message is purchase-specific.**
`app/actions.ts:169` returns 「購入情報の取得に失敗しました」 also when the grant lookup
fails. Fail-closed behaviour is correct; wording only. Fix: neutral text such as
「紐付け情報の取得に失敗しました。再読み込みしてください」 (update the purchase refusal test
if it pins the string).

**N4. Tautological catalog test.** `supabase/tests/database/subsidy_grant_write_guards.test.sql:218-220`
compares string literals, not catalog state; the real ordering check is lines 214-217.
Either delete it or rewrite it against `pg_trigger`. Also `:505-507` pins only SQLSTATE
42501 (message NULL) for the admin `grant_revision` write; pin the message the first
`subsidy_items` guard raises.

## Checks performed (no finding)

1. **Bypass / reachability.** All definer writers of `public.transactions` were
   enumerated (`grep` of every migration, multi-line and dynamic-SQL variants included):
   grant RPCs (intended bypass), purchase RPCs (`20261208140000_...:1379-1383` and the
   `l.role = 'purchase'` lookups of update/delete/decide), PR6 purchase correction, and
   `delete_group_year_data` (refuses any linked row, `20261208100000_...:885-890`). None
   reaches a grant row. FK cascades from `accounting_groups` cannot delete grant rows:
   `subsidy_item_links.transaction_id` is `ON DELETE RESTRICT`
   (`20261208100000_...:46`). `v_ledger_transactions` is a join view (not auto-updatable)
   and `security_invoker`. No `SET NULL` FK updates transactions. Upserts hit the
   BEFORE UPDATE trigger. JWT claims and GUCs are not consulted.
2. **Helper ACL / leak.** Owner postgres, `search_path=''`, STABLE definer, EXECUTE only
   `authenticated, anon`; `private` is not in PostgREST `api.schemas`
   (`supabase/config.toml:13`), so no client can call it directly. The only oracle is
   the guard itself, which fires only on rows the caller already passes RLS UPDATE/DELETE
   for. Same exposure class as PR4 `transaction_subsidy_link_state` (granted to
   authenticated since PR4). Accepted.
3. **Comparison.** `transactions` has no generated columns, so `to_jsonb(NEW)` in a
   BEFORE trigger is complete; `id`, `created_at`, `subsidy_purchase_revision` and future
   columns are compared. Equal values give equal jsonb (same session TimeZone for both
   sides). DELETE is refused for any grant link incl. rejected/soft-deleted.
4. **Ordering.** `a_guard_subsidy_grant_direct_writes` sorts (C) before
   `guard_received_subsidy_grant`, `guard_transactions_subsidy_links`,
   `guard_transactions_write`, `reject_claimed_transaction_receipt`,
   `subsidy_purchase_direct_write_guard`, `zz_transactions_version`. The post-condition
   aborts the migration if prod has any other earlier BEFORE trigger — fail-safe, and
   §11.4 re-checks the trigger list after deploy.
5. **Earlier guards unchanged.** md5 pins (CR-normalised) recomputed from migration
   sources for PR5c purchase guard, PR6c linked-item guard, PR4 link guard and 7a
   received guard: all four match.
6. **Locking.** Refused writes take only the tx row lock (GetTupleForTrigger) and an
   unlocked link read; remarks-only writes then take PR4 item `FOR SHARE` after the tx
   row, matching spec §4.3 order (transactions → items) used by the grant RPCs
   (`20261208180000_...:759,808`). Link existence cannot change under an existing row
   (grant links are inserted only with their transaction, `:712`; no grant-link delete
   path; received links immutable).
7. **Live 7b app compatibility.** The only direct transaction writers in the app are
   `createTransaction` (insert), `updateTransactionStatus`, `updateTransaction`,
   `deleteTransaction` (`app/actions.ts`); grant operations use the RPCs
   (`app/(authenticated)/subsidies/grant-actions.ts:63`); admin client is used only for
   storage/settings. A pre-N1 7b app that somehow reached a grant row would now get a DB
   42501 (fail closed); its UI already hides those controls (7b E2E 13). §11.1
   combinations hold.

## Deviation judgments

| Deviation | Judgment |
|---|---|
| `version` excluded from the compare; caller version refused earlier by `zz_transactions_version` | Accept. Spec §9 lists `version` in the allowlist; a version+content change still gets the 7c key; version-only gets the global key (pgTAP `:326-331`). |
| Helper EXECUTE to `anon` as well as `authenticated` | Accept. The guard runs as the caller; anon has `USAGE` on `private` since `20261206140000`; RLS gives anon no rows anyway (`:393-397`). No new exposure (see check 2). |
| `service_role` outside 7c | Accept. Spec §9 scopes to `authenticated`/`anon`; PR4/PR5c precedent. Residual: service_role can still move a *pending* grant's approval fields directly (pre-existing since 7a); the app uses the admin client only for storage/settings. |
| N1 keeps the old fail-closed message on lookup errors | Accept behaviour; wording nit N3. |

## Test assessment

- **T5 expectation change** (`subsidy_links_guards.test.sql:385-393`): not a weakening.
  The cell still asserts 42501 refusal; T5 itself is re-asserted with the 7c trigger
  disabled (`subsidy_grant_write_guards.test.sql:361-373`, plus T3 and 7a immutability).
  Mention the intentional change in the PR body (spec §10.1).
- No other suite expects the old grant keys from an API role (grep: remaining
  `subsidy_grant_received_immutable` / T3 / T4 expectations run as owner or on purchase
  rows; `subsidy_purchase_write_guards.test.sql:228` remarks edit still allowed).
- Coverage vs §10.1 7c list: every forbidden column (incl. `id`, `created_at`, revision,
  combined remarks+wallet) × pending/received/rejected × 会計/admin, creator and
  soft-deleted history; same-value full-row and remarks-only; no-op no version bump;
  precedence over T3/T4/T5/7a; DELETE for all states/actors; link writes denied; all five
  grant RPCs after the guard (incl. admin void); purchase/unlinked/legacy unchanged;
  `grant_revision` protection. Byte-identical check after refused writes. Good.
- Races 16-17 (`scripts/test-subsidy-grant-concurrency.sh:361-388`) are meaningful:
  16 proves the guard key wins over 7a immutability after waiting on the confirm and that
  totals/version are untouched; 17 proves the remarks path bumps the version so a stale
  confirm conflicts (55000) without class-40, and a fresh retry succeeds. Gated on the
  trigger so the 7a-only run still works.
- Vitest `tests/actions/subsidy-grant-direct-refusal.test.ts` + purchase refusal suite:
  18/18 pass (`npx vitest run` on both files). The "unlinked rows" case only asserts the
  refusal is absent (weak but adequate).
- Not run by the reviewer (scope): `supabase test db`, `db lint`, concurrency scripts,
  build, e2e. Ship decision assumes the implementer's runs of these passed.
