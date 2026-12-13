# Review: Issue #215 PR B2 (unlink_subsidy_purchase)

- Branch: `feat/issue-215-b2-unlink` (worktree `/home/yuulis/musenken-finance-app-issue-215-b2`)
- Commits: `785f1d5` (DB), `6897215` (app); base `origin/develop` `5bb6e28`
- Binding design: `.claude/docs/plans/issue-215-pr-b-applicant-link.md`, Addendum A.2 / A.3 / N1-N2
- Reviewer: general-purpose-opus, 2026-12-14

## Verdict

**Ship. No M (must-fix) findings.** S1 is a small fix (about 3 lines of SQL and 2 of TypeScript) and should
land before merge unless the user confirms that refusing legacy `accepted` is intended. S2 is a gap in the
test evidence, not a code defect.

## Validation performed

| Check | Result |
|---|---|
| pgTAP `subsidy_unlink_purchase.test.sql`: run inside one `begin; … rollback;` file with `ON_ERROR_STOP`, after applying develop migrations `20261213100000`..`20261216100000` + B2 with their own `BEGIN;/COMMIT;` lines stripped | 67/67 ok, no `not ok`, psql exit 0 |
| Shared DB after the run | `md5(prosrc)` of `link_existing_subsidy_purchase` = `ffad93623decc07963ad174cb07591a4` (unchanged); `unlink_subsidy_purchase` absent; latest `schema_migrations` row still `20261212100000` |
| vitest (7 touched suites) | 201/201 pass |
| `tsc --noEmit` | clean |
| eslint on changed ts/tsx | clean |
| `scripts/test-subsidy-purchase-concurrency.sh` | **not run** (it commits and toggles the flag; the shared DB must not be changed). Reviewed statically. |
| e2e | not run |

## Confirmed correct (no action)

- **ACL / definer**: `SECURITY DEFINER`, `SET search_path = ''`, owner postgres, `REVOKE ALL … FROM PUBLIC, anon, authenticated, service_role` then `GRANT EXECUTE … TO authenticated` (migration:211-215). The post-condition block (223-244) asserts the overload count, definer, search_path, owner, anon/service_role without EXECUTE, and authenticated with EXECUTE. It makes no flag=false assertion. The pgTAP catalog checks also confirm that PUBLIC holds no grant.
- **Actor gate**: `private.subsidy_purchase_actor()` refuses an anonymous caller, a pending password change, a missing profile, and Tier 7 (pgTAP: Tier 7 with 会計 role is denied, link untouched).
- **Applicant privilege**: the owner gate requires the creator and `pending` (105-109). The every-item-own check runs **under the item locks** (126-131), as in B1 `link_existing`. Deny matrix covered: another member's expense, own approved, own refunded, own rejected, mixed-owner items, past-FY expense, past-FY item, deleted, no links, stale tx/item versions, invalid input.
- **Privileged path**: 会計/admin may unlink `pending` or `approved`. An approved expense needs a reason; a blank reason does not count. The approval fields are kept (asserted: approver, approved_at, status, amount, wallet, receipt). `refunded` raises consult, `rejected` raises state_invalid, and a past FY is admin only (all tested).
- **Item side**: `assert_items_mutable` refuses frozen items (filing_locked / 提出済 / 受領済 / received grant) as locked and 領収書受領済 as consult. The explicit 未執行 check raises consult. The fail-closed allow-list (146-155) is unreachable today but harmless. The 11-state x 4-actor matrix passes (24 ok / 20 refused). `filing_locked` is one-way (PR6 lifecycle:123-131), so an item that was ever filed can never be unlinked. Filing snapshots and claimed receipts therefore stay consistent.
- **Lock order**: the transaction is locked `FOR UPDATE`, then the items `FOR UPDATE` in id order (`subsidy_purchase_lock_items`). This matches `delete_linked_purchase`, `update_linked_purchase`, `link_existing`, and the PR4 deferred invariant (tx then items). It is compatible with `set_subsidy_status` (linked txs FOR SHARE, then the item). The allocation re-read after the item locks plus `check_expected` closes the TOCTOU window. 40P01/40001 are mapped to 55000.
- **Derived state**: after the DELETE, `assert_subsidy_link_invariants` returns early when the link count is 0 (PR4:570-572), so no item lock is taken at commit. `guard_subsidy_purchase_direct_writes` then treats the row as ordinary: the pgTAP owner plain edit and the 会計 Data API approval both succeed. `get_budget_usage` (dual mode counts linked real transactions once, with or without links) and `get_wallet_balances` are unchanged (asserted for the pending and approved cases). No item status changes. One tx version bump, one `subsidy_purchase_revision` bump, and one version + purchase_revision bump per affected item (asserted). One audit row (asserted).
- **Feature flag**: not required, consistent with `delete_linked_purchase` / `update_linked_purchase` (tested with the flag off). `link_existing` still requires it.
- **Server action**: `unlinkSubsidyPurchase` goes through `executePurchase`. It resolves auth server-side, refuses Tier 7, validates input with a strict zod schema (keys map 1:1 to the SQL arguments), calls the RPC with the user's own Supabase client (RLS/`auth.uid()`), and checks the result identity and operation. No client value is used for authorization. The `UNLINK_ERROR_MESSAGES` override is guarded by `Object.hasOwn`.
- **Types diff**: only the new `unlink_subsidy_purchase` function entry.
- **Tests not weakened**: the only removed lines in `tests/` are import and mock-signature lines that were widened.

## Declared deviations: judgment

| Deviation | Judgment |
|---|---|
| Version check before the owner gate (migration:98-109) | **Accept.** Same order as B1 `link_existing` (reviewed and in production). The caller already passed the visibility check, so a conflict reveals nothing new, and both answers refuse. Tested (pgTAP:390). |
| Only `approved` counts as approved; legacy `accepted`/`receipt_received` → state_invalid | **Disagree, see S1.** |
| Extra audit field `removed_allocations` | **Accept.** It duplicates `old_data.allocations` but keeps the `_rpc` metadata self-contained; tested. |
| `canUnlink` as a separate prop | **Accept.** The callers compute it with the same `!isReadOnly` guard as their sibling actions. |
| Separate `UNLINK_ERROR_MESSAGES` map | **Accept.** It is scoped to the unlink action only, so the shared texts for the other operations are unchanged. |
| Concurrency script accepts P0002 | **Accept, justified.** `decide_linked_purchase` and `update_linked_purchase` check "has purchase links" before the version check, the same as `delete`. When unlink wins, the loser legitimately sees `subsidy_purchase_not_found`. The handler still compares `SQLERRM` to the exact expected key per case, so an unrelated P0002 (for example `subsidy_item_not_found`) or a 55000 where P0002 is expected still fails. Class 40 is still never accepted. |

## Findings

### M (must fix before ship)

None.

### S (should fix)

**S1: Legacy confirmed `accepted` purchases can be linked but never unlinked.**
`supabase/migrations/20261217100000_issue215_unlink_subsidy_purchase.sql:115-120,187`.
`accepted` is still in the `approval_status` enum. It is still **settable today**: `components/transaction/admin-fields.tsx:102` offers it for expenses, and `lib/transaction-approval.ts:44-45` keeps the original approver, so approved→accepted yields an `accepted` row with `approved_by`/`approved_at`. PR5 treats that row as a confirmed purchase (`private.subsidy_purchase_is_confirmed`, PR5:584-601). `link_existing_subsidy_purchase` (B1:149-152), `update_linked_purchase` and `delete_linked_purchase` (PR5:1825-1835) all accept it. Unlink alone refuses it with `subsidy_purchase_state_invalid`. Once linked, the direct-write guard blocks moving it back to `approved`, so the only remaining exit is deleting the expense. `receipt_received` (as an approval status) is no longer offered in the UI; it matters only for historical rows. Production row counts were not checked.
Fix (mirror the sibling RPCs):
- SQL 115: `IF NOT (v_tx.approval_status = 'pending' OR private.subsidy_purchase_is_confirmed(v_tx.approval_status, v_tx.approved_by, v_tx.approved_at)) THEN … state_invalid` (`refunded` is already caught at 112).
- SQL 118: `IF private.subsidy_purchase_is_confirmed(...) AND v_reason IS NULL THEN … reason_required`.
- SQL 187: `'approval_preserved', v_tx.approval_status <> 'pending'` (same expression as B1 `link_existing`).
- `lib/roles/permissions.ts:452`: `return tx.approval_status === PENDING || (tx.approval_status !== "refunded" && isConfirmedPurchase(tx));` (add `approved_by`/`approved_at` to `UnlinkSubsidyRef`).
- `components/transaction/unlink-subsidy-dialog.tsx:37`: `const approved = transaction.approval_status !== "pending" && isConfirmedPurchase(transaction);` (add the two fields to the `transaction` prop type).
- pgTAP: add an `accepted` + approver fixture for 会計 (reason required → ok, `approval_preserved` true) and an `accepted` row without an approver (state_invalid).

If the user instead wants the strict reading of "APPROVED", keep the refusal. In that case, record it in the PR body and in `docs/manual/business-flows/flows.md` as a deliberate dead end (delete only), and pin it with a pgTAP case.

**S2: The design's 審査通過→領収書受領済 race was replaced and not recorded.**
`scripts/test-subsidy-purchase-concurrency.sh:520-541` (cases 18a/18b). Design A.2 lists "unlink vs `set_subsidy_status` 審査通過→領収書受領済" as an acceptance case. The script races 受付済→却下 instead. The lock prelude is the same function, so the risk is low. However, the receipt-evidence transition is the one pair where losing the race would leave a 領収書受領済 item counting a purchase that no longer exists. Fix: add case 18c with an item at 審査通過 and the `approved`→`receipt_received` call, so that either side wins and the loser gets `subsidy_status_conflict` / `subsidy_purchase_conflict`, with no class-40 error. Alternatively, state the substitution in the PR body. Also run the script once on an isolated DB before merge; this review could not run it.

### N (nice to have)

- **N1 Past-FY menu on `/applications`** (`lib/roles/permissions.ts:448-454`). `isReadOnly` on `/applications` gates club-type rows only, not the fiscal year. A non-admin therefore sees an enabled 「支援金の紐付けを外す」 on a past-year row, and the RPC then answers `subsidy_past_year_denied`. The sibling `canDeleteLinkedPurchase` has the same gap; `canLinkOwnExpenseToSubsidy` does not. Fix: `if (!isAdmin(access) && tx.isCurrentFiscalYear !== true) return false;` and add `isCurrentFiscalYear` to `UnlinkSubsidyRef` (the ledger already passes `isReadOnly` for past FY).
- **N2 Applicant with mixed-owner items** sees an enabled menu item, and the RPC refuses it with the tailored `permission_denied` text. This is acceptable because `TransactionSubsidyLink.items` carries no `applicant_id`. Optionally include `applicant_id` in the link items and pre-disable the item for the creator.
- **N3 Self-involvement audit flag**: 会計/admin may unlink an approved expense they created themselves. No money moves, so this is not an escalation, but `correct_linked_purchase_allocation` flags self-involvement and this RPC does not. Fix: add `'self_involved', v_tx.created_by = v_actor` to the `_rpc` metadata (migration:185-193) and append 「本人の経費申請」 to the audit display when it is true.
- **N4 Manual wording** (`docs/manual/business-flows/flows.md`, 「データベースでの扱い」). The doc says the losing side always sees 「更新されています」 and reloads. When unlink wins against an approval or edit, the loser instead sees `subsidy_purchase_not_found` (「対象の経費申請が見つかりません。再読み込みしてください」). Reword to: 「もう一方は『更新されています』または『見つかりません』と表示され、再読み込みします」. Also, the `features.md` heading date (2026-12-13) is the decision date, not the delivery date; the heading should use the delivery date.
- **N5 pgTAP gaps (pin existing behaviour)**: `subsidy_group_filing_denied`; a 審査通過 item frozen by a **received grant** (not only by filing_locked); an applicant whose linked item is not visible to them (`subsidy_item_not_found`); and the S1 case in either form.
- **N6 Dialog reload keys** (`components/transaction/unlink-subsidy-dialog.tsx:17`). Add `subsidy_item_not_found` so that a hidden or deleted item also closes the dialog and reloads.

## Out of scope / not verified

- Production data: the number of linked `accepted` / `receipt_received` purchases was not checked (S1).
- The concurrency script and e2e were not executed (see Validation).
