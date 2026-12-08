# PR6a review — commit c72495f (`feat/subsidy-pr6a-schema`)

Reviewer: general-purpose-opus (Claude only, read-only). Date: 2026-12-08.
Scope: `supabase/migrations/20261208160000_subsidy_pr6_lifecycle.sql` (M below),
`lib/database.types.ts`, three new pgTAP files, the edited
`subsidy_status_rpc.test.sql`, `scripts/test-subsidy-lifecycle-concurrency.sh`.
Authority: `.claude/docs/plans/subsidy-pr6-spec.md` (Q1=A, Q2=B, Q3=A).

## Verdict

**Ship** 6a to prod ahead of 6b. No blocker. One deploy precondition (P1) and
should-fix items that belong in 6b/6c or a follow-up, not in front of this deploy.

## Method

- Read the full migration, the spec, the PR2 `set_subsidy_status` body
  (20261208120000:239-436), the PR5 helpers (20261208140000:155-1094), the PR5c
  guards, and `claim_receipt_cleanup`'s only previous definition
  (20261025122000).
- Ran read-only catalog queries on the local DB: triggers, ACLs, RLS policies,
  function owner/definer/search_path, and the `transactions` / `can_read_group` /
  `is_officer_reader` definitions.
- Grepped `app/`, `lib/`, `components/`, `scripts/`, `supabase/tests/` for
  callers and for stale 7-argument signatures. None found.
- Did not run pgTAP, the concurrency scripts or a DB reset (forbidden).

## 1. Compatibility with the deployed PR5b app

| Path | Finding |
|---|---|
| `app/(authenticated)/subsidies/manage/actions.ts:79` | Calls by name with 7 params; `p_reason`/`p_approved_amount` may be omitted. There is one overload (verified in M:1449-1455 and in the catalog), and the new trailing param is defaulted. PostgREST resolves it. OK. |
| Legacy branch M:684-828 | Line-by-line the same as PR2:239-436, with three differences: (a) dispatch through an unlocked `ledger_mode` read, then a re-check under `FOR UPDATE` (55000 on mismatch); (b) `p_partial_purchase_confirmed` validation (always NULL from PR5b); (c) the whole body sits in a subtransaction that maps 40P01/40001 to `55000 subsidy_status_conflict`. The PR5b mapper already knows that key. The legacy classifier is untouched. OK. |
| `lib/subsidy-status.ts` decoder | Zod objects are non-strict, so `linked` and `effects.filing_snapshot` are stripped. Legacy results are unchanged. Linked results with new warning keys fail closed (see S3). |
| `lib/receipt-storage.ts` | The TS pre-check does not yet read filings (that is 6b), but the DB claim (M:1360-1398) is authoritative and returns false for a filed path. The filings table is empty at deploy. OK. |
| Freeze guard M:114-145 | Binds only `OLD.filing_locked` rows. The migration asserts there are none (M:23-25), and only the linked branch of `set_subsidy_status` sets the lock, which requires linked purchase evidence. Legacy writers are unaffected. OK. |
| `confirm_linked_item_receipt` M:208-267 | Same checks, errors, UPDATE and result shape as PR5:1020-1094. The counts move into the helper with identical predicates (live tx, confirmed, pending, invalid). OK. |
| `claim_receipt_cleanup` M:1360-1398 | Identical to the 20261025122000 body except the lock list and the extra `EXISTS`. Owner and ACL are restated. Lock order (transactions, items, audit_logs, filings) matches the filing writer's acquisition order (item ROW EXCL, then audit_logs, then filings), so there is no new deadlock. OK. |
| Types | Regenerated output matches the catalog, apart from an unrelated `v_ledger_transactions` nullability difference that comes from my local CLI being 2.121 instead of the CI's 2.120. |

## 2. Security

- `set_subsidy_status` and `correct_linked_purchase_allocation`: owner postgres,
  SECURITY DEFINER, `search_path=""`, EXECUTE only for `authenticated` (catalog
  verified). New private helpers have no API EXECUTE.
- `subsidy_item_filings`: ACL is `authenticated=r`, `service_role=r`, no anon,
  and no write grants for anyone but the owner. RLS is on. The permissive
  policy is `is_accounting_or_admin() AND NOT is_tier7()`. Restrictive
  policies are `auth.uid() IS NOT NULL AND is_active_member()` (stricter than
  the spec; acceptable) and the password gate. Snapshot contents are a subset
  of what 会計/admin can already read: 会計 is an officer reader, so
  `can_read_group` is true for every group, and snapshot rows were live at
  filing time and are frozen afterwards by T6. Not in `supabase_realtime`
  (`puballtables = f`).
- Append-only: BEFORE UPDATE/DELETE and BEFORE TRUNCATE triggers raise for
  every role. No cascades point into the table.
- Correction RPC: `subsidy_purchase_actor()` covers auth, `auth.role()`, the
  password gate, active profile and Tier 7. Then `is_admin` (会計 alone gets
  42501), `can_file_into_group(tx group)`, and visibility. Self-correction is
  allowed and `self_involved` appears in both the audit and the result (Q2 = B).
  A reason is required. There is no past-FY check, as specified.
- `set_subsidy_status` linked branch: same auth, password, Tier 7, role,
  `can_file_into_group` and FY checks as PR2, in the same order.

## 3. Data integrity / concurrency

- Lock order: linked status takes tx `FOR SHARE` (ORDER BY id; LockRows sits
  above Sort, so rows lock in id order), then item `FOR UPDATE`, then re-reads
  the T1 set. Correction takes tx `FOR UPDATE`, then items `FOR UPDATE ORDER BY
  id`, then re-reads allocations. PR5 RPCs and PR4 T6 follow the same
  tx-then-item order, and I found no new inversion. The only known inversion
  is R4 (the deferred I4 check on a manager group change), which is pre-6c
  and limited to linked items.
- Exception mapping (M:1057-1059, M:1343-1349) catches only
  `deadlock_detected` / `serialization_failure`, plus the PR5 cast family in
  the correction RPC. Business RAISEs propagate unchanged. 40001 cannot occur
  under READ COMMITTED with row locks. Nothing unrelated is swallowed.
- Version bumps: one item UPDATE per status change (with `filing_locked` in
  the same statement); the correction does one tx UPDATE plus
  `bump_items(v_changed)`. The dry-run projections match.
- Freeze guard covers every UPDATE writer (Data API, definer RPCs,
  service_role, owner). Trigger order runs it after the PR2c status guard and
  before the S3/S4/S5 guard. No later BEFORE trigger rewrites content columns
  (only `zz_*_version` touches `version`). Hard delete of a filed item is
  blocked by the filings FK (RESTRICT), and every locked item has at least
  one filing.
- Migration assertions: no locked rows and flag `'false'` before;
  one overload and flag `'false'` after.

## 4. Replaced PR2 assertions (`subsidy_status_rpc.test.sql`)

These are genuine replacements, not weakening:

- The signature strings moved to 8 args.
- "does not read transaction rows" became "never writes transactions" plus a
  FOR SHARE presence check. The spec requires FOR SHARE (section 4.2).
- The three "linked blocked" assertions (~597/615/645) became:
  - paid entry stays `linked_lifecycle_not_available`, in dry-run, execution
    and flag-true;
  - a full golden JSON for linked P→I (warn, reason blocker);
  - execution raises the first blocker (`subsidy_reason_required`);
  - P→A applies regardless of the flag, with exactly one version bump.

  Together with the 400-case linked matrix in `subsidy_linked_lifecycle.test.sql`,
  this is stronger coverage than before.

## 5. Findings

### P1 (deploy precondition, not a code defect)

M:26-31 / M:1456-1461 abort the migration if `subsidy_linked_ledger_enabled`
is anything but `'false'`. develop auto-deploys to the staging DB. If staging
was ever left with the flag `'true'` (for example after manual testing), the
staging migration fails, which is safe but blocks the pipeline. Before merging
to develop, run a read-only check on staging and prod that the flag is
`'false'` and there are 0 `filing_locked` rows.

### Should-fix (follow-up; not blocking 6a)

- **S1. Correction cannot reach a soft-deleted item**
  (M:1168 → `subsidy_purchase_lock_items` → `subsidy_purchase_items_visible`
  requires `deleted_at IS NULL`).
  - Scenario: a linked, unfiled item with a refunded purchase is soft-deleted
    (still allowed by design section 8 and spec section 7). The correction
    then raises `P0002 subsidy_item_not_found`. PR5 update/delete refuse
    refunded purchases, so that purchase can never be unlinked or
    re-allocated in-app.
  - Fix (6b/6c or a follow-up): let the correction lock soft-deleted union
    items for *removal-only* pairs, or refuse soft-delete of linked items
    that have refunded purchase links.
- **S2. Pre-6c, the C → S snapshot can claim an acknowledgement that was
  never given** (M:981-984).
  - The snapshot sets `partial_purchase_confirmed = partial_purchase` for
    C → S. Until 6c, a manager Data API edit can raise `requested_amount`
    while the item is in C. A later C → S filing then records
    `partial_purchase_confirmed: true` although nobody acknowledged it.
  - Reachable only for linked items with links, of which there are none in
    prod. 6c closes it. Keep 6c's `requested_amount` guard mandatory before
    the flag is ever enabled.
- **S3. The PR5b decoder rejects linked results after a commit**
  (`lib/subsidy-status.ts` warning and blocker-field enums).
  - With 6a, a 会計/admin who bypasses the PR5b UI (calling the server action
    or the RPC directly) can execute linked transitions. When the result
    carries `linked_purchases_preserved` and similar keys, the action returns
    「ステータスの更新に失敗しました」 even though the change committed.
  - Not reachable through the UI, and there are no linked items. 6b must
    widen the enums, as planned.

### Nits

- **N1.** M:1041: the audit `_rpc.partial_purchase_confirmed` records the
  raw parameter, so C → S writes NULL while the snapshot says true. Record
  the effective `v_partial_confirmed` (or both) for audit readability.
- **N2.** M:651-653: the `p_partial_purchase_confirmed` misuse check runs
  before the auth checks, so an unauthenticated caller gets 22023 instead of
  42501. This is harmless and the same as PR2's input-first order.
- **N3.** Classifier deviation: S → C requires evidence plus a fresh partial
  acknowledgement (spec cell "W", no ᵉ). It is justified, because it keeps the
  "C ⇒ acknowledged" invariant that C → S relies on, and it is tested. Record
  it in the spec or PR body.
- **N4.** Linked FOR SHARE vs a trusted multi-row UPDATE of several linked
  transactions in non-id order could deadlock. It is mapped to 55000 on the
  status side. PR5c already blocks Data API writes to linked purchases, so
  only service-role/owner batch writers remain. Theoretical.
- **N5.** `subsidy_item_filings.filed_by → profiles` (NO ACTION) blocks a
  hard delete of a profile that filed. That is consistent with the
  soft-delete-only member flow, and worth noting in the manual.

## 6. Answer to focus item 6

It is acceptable.

Linked items and links cannot come into existence while the flag is `'false'`:

- Data API inserts get `legacy_virtual` (S1, PR4:784).
- `record_subsidy_purchase`, `link_existing_subsidy_purchase` and adding pairs
  in `update_linked_purchase` / the correction all require the flag
  (PR5:1142, 1346, 1637; M:1213).
- `subsidy_item_links` grants only SELECT to `authenticated` and nothing to
  `service_role`.
- Conversion is PR8.

The only routes are trusted SQL, or an admin flipping `system_config` (allowed
by the `system_config_admin_all` policy; this existed before 6a and is outside
this change).

If a stray linked item exists without links, the PR5b UI still blocks it
client-side (`getSubsidyStatusTargetRestriction` returns `consult` for
linked). A direct RPC call could move it among pre-approval, V and U states,
but it can never reach C or S, and so can never set the filing lock:
evidence needs `confirmed_count > 0`, which needs a purchase link. Running
linked transitions regardless of the flag is the spec's explicit contract
(section 1.4).

## Incident disclosure

While checking type freshness I ran `npm run db:types`. That script redirects
into `lib/database.types.ts`, so it overwrote the tracked file with my
CLI-2.121 output (a one-line `v_ledger_transactions` nullability diff). I
restored it immediately with `git checkout -- lib/database.types.ts`.
`git status` is clean, and the file is byte-identical to c72495f. No DB write
was made.
