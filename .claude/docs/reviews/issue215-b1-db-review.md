# Review: Issue #215 PR B1 — database part (commit 7c7e9ff)

Date: 2026-12-13. Reviewer: general-purpose-opus (read-only).
Worktree: `/home/yuulis/musenken-finance-app-issue-215-b1`, branch
`feat/issue-215-b1-pre-approval-links`, reviewed `git show 7c7e9ff` only.
Design: `.claude/docs/plans/issue-215-pr-b-applicant-link.md` (+ addendum 2026-12-13).
`MIG =` `supabase/migrations/20261216100000_issue215_pre_approval_purchase_links.sql`.

## Verdict

**Ship once S1 and S2 are done. There are no M findings.** The DB code is correct and
the security gates hold. The two S items concern test evidence only: one new
assertion passes for the wrong reason, and the new race cases have never run.

## How this was verified

- Every restated body was diffed against the live definition dumped from the local DB.
  The only differences are the intended #215 hunks (`link_existing_subsidy_purchase`,
  `update_own_subsidy_item`, `guard_subsidy_items_linked_content`,
  `subsidy_purchase_assert_items_allocatable`). Everything else is verbatim, and that
  includes the 40P01/40001 → 55000 mapping, the refunded first-attach rule, the
  `mutable`, `allocatable` and `year` checks, and the single version bump.
- The migration was applied inside one `begin; … rollback;` on top of the three
  develop migrations the local DB lacks (20261213/14/15). ACLs, owner, `prosecdef` and
  `search_path=""` are identical to the pre-migration state. The new md5 values
  `c9dadd3ff303a4b8dccd29104decb8da` (link_existing) and `d8e112c32d3a4801c76c58917a055b44`
  (guard) match the moved pins exactly.
- pgTAP suites, each run in its own rolled-back session with B1 applied:
  `subsidy_issue215_pre_approval_links` 83/83, `subsidy_linked_lifecycle` 106/106,
  `subsidy_purchase_rpc` 216/216, `subsidy_grant_write_guards` 246/246,
  `subsidy_linked_item_guards` 58/58, `definer_search_path`, `subsidy_purchase_write_guards`,
  `subsidy_grant_lifecycle`, `read_visibility`, `subsidy_filing` and `subsidy_status_rpc`
  are all green. Two suites fail, and both fail identically without B1. The cause is
  the dirty shared DB, not this change (see N8).
- Adversarial probes, run in a rolled-back session:
  - another member B, stale version → `subsidy_purchase_conflict`; fresh version →
    `permission_denied`. B can already read that version through RLS, so nothing leaks.
  - own soft-deleted item → `subsidy_item_not_found`.
  - duplicate item ids → `subsidy_invalid_input`.
  - applicant `update_linked_purchase` adding another member's 受付中 item → `permission_denied`.
  - a same-group UUID in upper case is not treated as a group change.
  - an applicant Data API group change on a linked 受付中 item → `subsidy_item_linked_content_locked`.
  - A→P with *historical* (rejected) grant history and a purchase link → consult
    (`subsidy_transition_consult_required`). The SQL O6 branch is therefore correct.
- Afterwards `md5(prosrc)` of `link_existing_subsidy_purchase` on the shared DB was
  still `ffad93623decc07963ad174cb07591a4`.
- Not run:
  - `scripts/test-subsidy-purchase-concurrency.sh`: it commits, toggles the flag, and
    the DB is shared.
  - vitest `tests/lib/subsidy-status-linked.test.ts`: the worktree has no
    `node_modules`. The code was reviewed by reading it, and the mirror matches SQL.

## Security checklist (focus items)

| Item | Result |
|---|---|
| Applicant links another member's tx | Denied after `FOR UPDATE` (`created_by IS DISTINCT FROM v_actor`), MIG:140-144 |
| Applicant links own non-pending tx (approved / rejected / refunded) | Denied by the same gate; tested in the new file at :341-344 |
| Applicant links a tx that already has links | Denied (`v_current <> '[]'`), MIG:166-168. A concurrent link is caught by the re-read under locks, MIG:185-187 |
| Another member's items, including mixed own + other | Denied under the item `FOR UPDATE` locks, MIG:177-184; tested at :360-366 |
| Other group / past FY / legacy_virtual / filed / 領収書受領済 / terminal items | `allocatable`, `year` and `mutable` checks unchanged in behaviour; matrix at :299-330 |
| TOCTOU | Owner of tx checked under the tx lock; item owner checked under the item locks; status and version via `check_expected` after the locks |
| Lock order | tx `FOR UPDATE`, then items by id (`subsidy_purchase_lock_items`). Unchanged |
| Tier 7, password-pending, anon | `subsidy_purchase_actor()` rejects the first two; anon has no EXECUTE. All three tested at :383-394 |
| Definer, `search_path=''`, owner, REVOKE/GRANT | Restated; ACL identical to before (verified in the catalog) |
| Allocatable statuses | Exactly 受付中 / 受付済 / 申請中 / 審査通過, plus `ledger_mode='linked'` and the same group, MIG:47-65 |
| `update_own_subsidy_item` | Group change on a linked item with links → `subsidy_item_linked_content_locked`, under the item `FOR UPDATE`, MIG:414-420. 申請額 still editable at 受付中 |
| Guard 申請額 relaxation | Only when `OLD.status IN (pending, accounting_received, application_in_progress)`. Locked at 審査通過 / 領収書受領済 and at every other status. Group, applicant and FY are locked at every status, MIG:480-496 |
| O6 in-place replace | Exact-once anchor (fails closed otherwise); the PR7 body is kept (`v_grant_stats` asserted); the anchor text equals the live line 99 |
| TS mirror `lib/subsidy-status.ts:80-88` | Matches the SQL predicate |
| Post-condition block | Present; no flag=false assertion |
| Signatures / types | Unchanged; `CREATE OR REPLACE` with identical parameter names, so the types diff is empty |
| Prod safety (flag ON, linked data present) | No DDL on tables. Every function change only loosens or adds early refusals. No existing data is re-validated. A missing anchor aborts the whole transaction |

## Findings

### M (must fix)

None.

### S (should fix before merge)

**S1. The "grant history keeps the consult" RPC assertion passes for the wrong reason.**
`supabase/tests/database/subsidy_linked_lifecycle.test.sql:140` and `:160` create the
grant for item 16 as a **pending** income (`'98', 5000, 'income', 'pending'`). That gives
`pending_grant_count = 1`, so the classifier answers consult at its earlier
`subsidy_pending_grant_requires_cancel` rule (live classifier line 70). The new O6
branch `v_historical_grant_count > 0` is never reached. The assertions at `:678-681`
check only `class = consult` and `can_execute = false`, so they would still pass if the
grant-history clause were dropped from O6. The classifier matrix cannot cover this
either, because `cls()` reads grant history from the real fixture, which has none.
No SQL test therefore pins the safety half of Q3. I confirmed by probe that the SQL
itself is correct.
*Fix:* make tx `'98'` `'rejected'`; the fixture already sets `approved_by` and
`approved_at` for rejected rows. Then also assert
`pg_temp.st(item16,'pending','戻す',true) -> 'blockers' = '[{"code":"subsidy_transition_consult_required","field":null}]'`
and `private.subsidy_grant_aggregates(item16) ->> 'pending_grant_count' = '0'`. A
rejected grant link passes the I2/I3 invariants; this was checked by probe. If a
pending-grant case is still wanted, keep it as a separate item.

**S2. Concurrency cases 12–15 have no execution evidence, and CI does not run the script.**
`scripts/test-subsidy-purchase-concurrency.sh:394-451` is not invoked anywhere in
`.github/workflows/`, so the commit message's 「CI / クリーンなスタック専用」 overstates
what CI covers. The cases look correct on reading:
- Case 13 relies on `zz_transactions_version` bumping the version on a Data API approval.
- Case 12 relies on the 42501 `subsidy_purchase_rpc_required` raised by
  `guard_subsidy_purchase_direct_writes`.

They have still never been seen passing.
*Fix:* run the script once on a clean, non-shared stack, record the PASS line in the PR
body, and correct the wording ("not run in CI; run manually on a clean stack").

### N (notes / optional)

**N1. Deviation (1): the owner gate after the version check is accepted.** MIG:134-144
places the gate after `can_file_into_group`, the FY checks and the version check. For a
non-owner, every earlier answer is about data they can already read:
- `subsidy_purchase_tx_visible` equals the transactions SELECT RLS minus
  `is_active_member`, and an inactive member is stopped by `can_file_into_group` before
  the version check.
- The probe showed member B reads the same `version` through RLS.

The tx and item states are unchanged by any failing call. The only side effect is a
brief `FOR UPDATE` row lock on a visible tx until the statement errors, which
`update_linked_purchase` already allows. The precedence differs from
`update_linked_purchase` (PR5:1560, gate before version). This is intentional per plan
§4.5 and asserted at :354-356. Keep it; consider one comment sentence noting the
deliberate difference.

**N2. Deviation (2): the two pin moves are correct, not weakening.**
- `subsidy_conversion_rpc.test.sql:377-382` is PR8's "PR8 left the other RPC bodies
  alone" snapshot.
- `subsidy_grant_write_guards.test.sql:299-303` is PR7c's equivalent.

Both stay exact md5 pins of the new bodies (values verified above) with a comment
naming #215. Dropping them would have been weakening; moving them is the intended
maintenance.

**N3. Deviation (3): numbering cases 12–15 is fine.** Plan §6.2's "9–12" predates the
existing cases 9–11. The old "case 12 (audit failure) is covered by pgTAP" text was
correctly reworded at :451. Widening the `EXCEPTION WHEN` clause to 42501 does not loosen
the existing cases, because `SQLERRM` must still equal the expected key.

**N4. One in-migration self-check is vacuous.** MIG:544 tests
`strpos(v_definition, 'v_historical_grant_count > 0') = 0`. The *old* anchor
(`v_purchase_link_count + v_historical_grant_count > 0`) already contains that substring,
so the check can never fire. The same applies to the first LIKE in the new pgTAP at
:244. The exact-once anchor count (MIG:538-542) and the post-condition at MIG:627
(`…> 0%AND p_from NOT IN%`) do provide the guarantee, so this is not a defect.
*Fix (cosmetic):* use `IF pg_catalog.strpos(v_definition, v_new) = 0 OR pg_catalog.strpos(v_definition, v_old) > 0 THEN RAISE`.

**N5. The migration cannot be re-run.** The classifier anchor is gone after the first
apply, so a second run aborts at MIG:541; this was observed. That is acceptable and
fails closed, since migrations run once. Note it for any manual repair.

**N6. The allocatable post-condition is weak.** MIG:618-622 checks only that
`'application_in_progress'` appears in the body. The pgTAP matrix proves the behaviour,
so this is optional. A stronger form asserts that `'pending'`, `'accounting_received'`
and `'approved'` all appear, or calls the helper on a synthetic row.

**N7. Denial cases in plan §6.1 that are missing from the new file:**
- transfer tx
- grant-linked tx
- tx in a group the applicant cannot file into (`subsidy_group_filing_denied`)
- stale *item* version for the applicant (`subsidy_status_conflict`)
- soft-deleted item

These code paths are verbatim PR5 and are covered for 会計 in `subsidy_purchase_rpc`.
The soft-deleted and duplicate cases pass by probe. Adding the five rows to the table at
:340-350 would complete the applicant deny matrix cheaply.

**N8. Two suites fail on the shared local DB for reasons unrelated to B1.**
- `subsidy_conversion_rpc` #245 counts 46 conversion audit rows against 6 expected,
  because the shared DB contains earlier rows.
- `privileged_mutation_rpcs` errors with
  `transactions: linked subsidy transaction is locked`.

Both fail identically without B1. CI's clean stack is authoritative; no action is
needed for this PR.

**N9. Behaviour worth stating in the PR body.** With Q2 and Q3, an applicant can change
申請額 of their own 受付中 linked item through the Data API as well as through
`update_own_subsidy_item` (RLS `subsidy_items_update_own` plus the relaxed guard). This
includes an item that 会計 sent back from 受付済/申請中 and that carries approved
purchases. Group, applicant and FY stay locked, and hard delete is blocked by the
`ON DELETE RESTRICT` FK. This is as designed.

**N10.** `update_own_subsidy_item` repeats the `password_change_pending()` check
(MIG:287 and :293). This is pre-existing and restated verbatim, and it is harmless.
