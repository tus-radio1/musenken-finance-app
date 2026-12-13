# Review: Issue #215 PR B1 — application part (commit c8a04df)

Date: 2026-12-13. Reviewer: general-purpose-opus (read-only).
Worktree: `/home/yuulis/musenken-finance-app-issue-215-b1`. Reviewed `git show c8a04df`
against what the DB commit `4fb63a4` allows (`MIG =`
`supabase/migrations/20261216100000_issue215_pre_approval_purchase_links.sql`).
Design: `.claude/docs/plans/issue-215-pr-b-applicant-link.md` + "Addendum: user
decisions 2026-12-13" (B1 = everything except unlink).

Note: the DB review (`issue215-b1-db-review.md`) was written against `7c7e9ff`.
`4fb63a4` is that commit rebased onto develop (after PR A merged) with the review's
S1 (rejected grant fixture in `subsidy_linked_lifecycle.test.sql`), N4, N6 and part
of N7 applied. The function bodies the app relies on are unchanged between the two.

## Verdict

**Ship. No M findings.** One S (a stale sentence in the Japanese manual); the rest
are notes. Every UI condition matches the DB rule it mirrors, no server action trusts
client input for an authorization decision, no other member's data reaches the client,
and the test-expectation changes are deliberate and replaced by equal or stronger
assertions.

## How this was verified

- `npx vitest run`: 120 files / 1986 tests pass. `npx tsc --noEmit`: exit 0.
  `npx eslint` on the 48 changed TS/TSX files: clean.
- Not run: Playwright e2e (needs the app server and a clean stack) and pgTAP (DB part,
  already reviewed). The two "(needs B1 DB)" scenarios were checked by reading only.
- Each UI rule was compared line by line with the effective SQL in `MIG`
  (`link_existing_subsidy_purchase` MIG:78-259, `update_own_subsidy_item` MIG:270-437,
  `guard_subsidy_items_linked_content` MIG:449-490, allocatable helper MIG:37-66) and
  with `subsidy_item_links` RLS (`…pr4_link_foundation.sql:85-89`: readable when the
  item **or** the transaction is readable).

## (1) UI ↔ DB consistency

| UI rule | DB rule | Result |
|---|---|---|
| Row action `canLinkOwnExpenseToSubsidy` (`lib/roles/permissions.ts:503-514`): not Tier 7, flag on, `created_by = actor`, `pending`, `amount < 0`, kind `expense`, no `subsidy_link` (either role), no legacy `subsidy_item_id`, `fiscal_years.is_current` true (unknown → hidden) | Applicant branch MIG:111-166: actor (Tier 7 refused), flag, `can_file_into_group`, current FY for non-admin, owner + `pending` (after version), kind/amount/transfer/legacy FK/grant link, receipt, first attachment only (`v_current = '[]'`) | Match. `transaction_kind` is NOT NULL in the schema, so the `?? "expense"` fallback is dead code. Transfers are auto-approved, so the missing `transfer_id` in the row data cannot show the action wrongly. Club groups: `isReadOnly` hides the action, matching `can_file_into_group`. |
| Without a receipt the action is disabled (`components/transaction-row-actions.tsx:145-153`) | `subsidy_receipt_required` MIG:144-146 | Match |
| Dialog items = `readApplicantExpenseSubsidyItems` (own, current FY, active statuses), classified by `classifyExpenseSubsidyItem` with the group fixed to the expense's group | Own items under item lock MIG:177-183; `assert_items_mutable` (receipt_received → consult, filed → locked); allocatable (4 statuses, linked, same group); `assert_items_year` | Match. Other-group items are disabled with the PR A hint; an expense in a group the actor can no longer see gets `group_not_fileable`, which matches `can_file_into_group` refusing it. |
| Readers `readEligiblePurchaseItems` / `readEligibleManagerPurchaseItems` → `in(status, 受付中/受付済/申請中/審査通過)` + linked + not filed (`lib/subsidy-purchase-data.ts:20-26`) | Allocatable helper MIG:47-58 | Match. Pre-approval items are never `filing_locked`, so `mutable` cannot refuse them. |
| 会計 申請額 edit `checkLinkedItemEdit` (`app/(authenticated)/subsidies/manage/actions.ts:126-151`): 申請額 is exempt while the DB-read status is pre-approval; an unknown status stays locked | Guard MIG:471-487: 申請額 is free while `OLD.status ∈ {pending, accounting_received, application_in_progress}`; group/applicant/FY are always locked; any link role counts | Match, and fail-closed. `client-page.tsx:605` `requestedAmountLocked` follows the same rule; unknown link facts keep group/applicant locked. |
| Applicant 申請額 / group edit (`app/(authenticated)/subsidies/actions.ts:190-201`, `:244-246`) | `update_own_subsidy_item` MIG:414-420 refuses only a real group change on a linked item with links; 申請額 is allowed at 受付中 | Match. The pre-check reads links under RLS. The applicant can read every link of their own item, so the pre-check is exact, and the RPC mapping covers a race. |
| Applicant delete pre-check (`actions.ts:337-344`), 23503 mapping (`:373-374`) | FK `ON DELETE RESTRICT` (PR4:45) fires on any link row of any role or transaction state | Match. Counting every link, rejected ones included, is correct because the FK counts them too. Read error → refusal (fail closed). |
| O6 note (`status-change-dialog.tsx:68`, `lib/subsidy-status.ts:287-296`) + restriction mirror `lib/subsidy-status.ts:80-88` | Classifier anchored replace MIG:525-560: A/I → P with purchase links = warn; grant history = consult | Match (mirror verified in the DB review; vitest green). |
| `updateTransactionStatus` maps `subsidy_purchase_rpc_required` (`app/actions.ts:543-549`) | `guard_subsidy_purchase_direct_writes` raises `42501 subsidy_purchase_rpc_required` (`…pr5_purchase_write_guards.sql:52`) | Match. `purchaseErrorKey` accepts 42501 with that exact message. |

No case found where the UI offers an action that the DB refuses on a normal path, or
hides one that the DB allows for the intended actor.

## (2) Security

- **Server actions.** `linkExistingSubsidyPurchase` is unchanged: Tier 7 gate, strict
  zod schema, then the RPC decides. Applicants reaching it is intended, and the RPC's
  owner, first-attach and own-item gates are authoritative. `updateMySubsidyItem` and
  `deleteMySubsidyItem` take every lock fact from a DB read, never from the client.
  `updateSubsidyItem` decides the 申請額 exemption from the DB-read `status`.
- **The 会計 search action** (`app/(authenticated)/subsidies/purchase-search-actions.ts:12-27`)
  is unchanged. It is gated by `canLinkExistingPurchase` (会計/admin) plus the flag and
  stays unreachable for applicants. The applicant row action never calls it.
- **Data reaching the client.** `readApplications` is still `.eq("created_by", userId)`
  (`lib/applications-data.ts:29`). The new `subsidy_item_id` is the actor's own
  transaction's legacy FK, a bare UUID. `fiscal_years` is world-readable
  (`20260307151000_add_fiscal_years_policy.sql:1`), and its embed is unambiguous (one
  FK, `transactions_fiscal_year_id_fkey`). `applicantSubsidyItems` holds only the
  actor's own items and was already sent to the client for `TransactionForm`. No other
  member's data is added.
- **Tier 7.** The page skips the item reads, the helper returns false, the server
  action refuses, and the RPC refuses. That is four layers.

## (3) Correctness

- **Mixed badges** (`lib/ledger-subsidy.ts:47-67`, `components/ledger/subsidy-row-badge.tsx:38-39`):
  - excluded only when **every** item is 未執行 / 却下 / 申請拒否;
  - a single shared status gives its label (未執行 keeps the existing label);
  - mixed excluded statuses give the plain 「支援金対象外」;
  - any non-excluded or RLS-hidden item (`status` null) falls back to the normal
    badge, which is the safe direction.
  Labels come from the registry (却下 / 申請拒否), and tests cover all four cases.
- **Versions.** `buildLinkOwnExpenseInput` (`lib/expense-subsidy-items.ts:105-124`) sends:
  - `expected_tx_version`: the version of the rendered row;
  - `expected_items`: the `{id, status, version}` of each checked item, from the list
    the page rendered.
  It returns null on a missing version or an unknown item. The RPC compares both after
  the locks (MIG:185-187).
- **Conflicts.** `subsidy_purchase_conflict` / `subsidy_status_conflict` close the dialog
  and refresh (`link-own-expense-dialog.tsx:24,49`). Any other error keeps it open.
  A concurrent link by someone else bumps the tx version, so it surfaces as a conflict
  rather than as the applicant-only `state_invalid`.
- **Fail-closed reads.** All of the following fail closed:
  - both link pre-checks;
  - `isCurrentFiscalYear` undefined → hidden;
  - unknown item status → 申請額 locked;
  - unknown link facts → group/applicant locked.

## (4) Tests — the four `weakened_tests` hits

All four are deliberate D2 expectation changes, and none loses denial coverage:

| Location (removed) | Replacement | Verdict |
|---|---|---|
| `e2e/subsidy-purchase.spec.ts` (old :131-132) 申請中 item disabled + 「審査通過後に紐付けできます」 | Same scenario asserts the 申請中 item **enabled** with the notice, no notice on the 審査通過 item, and adds a `receipt_received` item asserted **disabled** with 「領収書受領済のため会計に相談してください」 | Equal or stronger: the e2e still pins a disabled reason |
| `tests/components/subsidy-link-checklist.test.ts` row `["審査待ちの品", "審査通過後に…"]` | The other four denial rows kept; a new test asserts the pre-approval item enabled with exactly one notice; the other-group count 2→3 is the same item now blocked by group | Deliberate |
| `tests/lib/expense-subsidy-items.test.ts` "blocks %s as not yet approved", ordering case, matrix | Positive notice cases. New "still blocks pre-approval items of another group / filed / legacy / not fileable". Ordering case moved to `receipt_received` (same property). The exhaustive matrix still asserts that only `{4 statuses} × linked × unlocked × own-or-unset group` is linkable (count 8) and that the notice ⇔ pre-approval. Terminal statuses stay pinned at `:68-69` | Equal or stronger |
| `tests/lib/subsidy-purchase-data.test.ts` `eq status approved` (manager) | `in(status, 4)` **and** "no `eq status`", plus a new applicant-reader assertion with the same filters; the current-FY and `applicant_id` assertions are kept | Equal |

`tests/actions/subsidy-manage-linked.test.ts` only swaps the message text. The fixture
now defaults to `status: "approved"`, so the old lock assertions still run at a locked
status, and a new `it.each` pins the lock at 審査通過 / 領収書受領済 / 提出済 / 受領済.

**"(needs B1 DB)" e2e — sound:**
- **Checklist submit at 受付済.** Goes through `record_subsidy_purchase` (needs B1's
  allocatable helper). It asserts one link row, the tx still pending and the item
  status unchanged.
- **Applicant row action at 申請中.** Goes through the applicant branch of
  `link_existing_subsidy_purchase`. It asserts:
  - the link row and the tx still pending;
  - the action disappears after the link;
  - 会計's approval dialog shows the notice and 「（申請中）」.

The 却下 badge scenario is correctly *not* marked: it needs no B1 SQL, because a
service-role status write bypasses the PR2 guard, which checks `current_user`, and
受付済 → 却下 with links was already allowed.

## (5) Docs (Japanese manuals)

All five files match the code and the decisions, and the nickname does not appear. One
stale sentence remains (S1).

## Findings

### M (must fix)

None.

### S (should fix before merge)

**S1. `docs/manual/project-status/features.md:255` still says only 審査通過 items can be ticked.**
The PR A bullet was edited to drop 「審査通過後に紐付けできます」 from the reason list.
It still opens with 「紐付けできる品目（審査通過・`linked`・提出による固定なし）だけチェックでき」,
which contradicts the B1 rule written three paragraphs below (:262-269).
*Fix:* change it to 「紐付けできる品目（受付中・受付済・申請中・審査通過のいずれかで `linked`・提出による固定なし。審査前の品目は #215 PR B1 から）だけチェックでき」, or append 「（#215 PR B1 で受付中〜申請中にも拡大）」.

### N (notes / optional)

**N1. The O6 note can contradict a blocked preview.** `status-change-dialog.tsx:68,244`
shows 「…受付中の間、申請者は申請額などを編集できます」 whenever from ∈ A/I, to = P and
links > 0. That includes the grant-history case, where the preview is `consult` and
cannot execute; the rejected/申請拒否 note behaves the same way. This is rare, since
grant history at A/I is near-impossible, but it is cheap to gate.
*Fix:* `const linkNote = preview?.can_execute ? linkedStatusChangeNote(...) : null;`.

**N2. The delete-blocked wording can be impossible to follow.** `lib/subsidy-item-links.ts:10-11`
says 「経費申請の内訳から外すか、経費申請を取り下げてください」. That cannot be done when:
- the link sits on a rejected purchase (kept as history);
- the purchase is approved or refunded;
- the purchase belongs to another member's expense that 会計 linked.
The wording is the plan's §5.5 text. *Fix (optional):* append 「（できない場合は会計に相談してください）」.

**N3. A failed item read shows a false empty state.** `app/(authenticated)/applications/page.tsx:79-82`
turns a failed `readApplicantExpenseSubsidyItems` into `[]`. The row action is still
offered, and the dialog then says 「紐付けできる支援金の申請がありません」
(`link-own-expense-dialog.tsx:71`), which is false. This is not unsafe, because the RPC
still decides. *Fix:* pass a `loadError` flag and show 「支援金品目の取得に失敗しました。再読み込みしてください」.

**N4. The pre-approval status list exists twice.** `lib/subsidy-status.ts:52`
(`PRE_APPROVAL_STATUSES`) and `lib/status-display.ts:153` (`SUBSIDY_PRE_APPROVAL_STATUSES`)
can drift apart. *Fix:* make the former re-use the latter.

**N5. Excluded items get no marker in a mixed purchase.** In a mixed purchase
(e.g. 却下 + 審査通過) the badge stays normal, and the details list suffixes only
pre-approval items (`subsidy-row-badge.tsx:51-55,83`). The 却下 item has no marker.
*Fix (optional):* also suffix 却下 / 申請拒否 / 未執行 in the details list.

**N6. The 会計 manage page now shows more items.** It renders a
「既存の経費申請を紐付け（…）」 button and a 「購入を記録」 entry for every
受付中〜申請中 item of every applicant (`app/(authenticated)/subsidies/manage/page.tsx:119-122`).
That includes past-FY items, which a non-admin 会計 then gets refused for with
`subsidy_past_year_denied`; this past-FY behaviour existed before for 審査通過 items.
Consider grouping the buttons or filtering by current FY for non-admins in a follow-up.

**N7. The applicant edit form leaves the group select enabled on a linked item.**
`components/subsidy-items-table.tsx` keeps 会計グループ editable on a linked item with
links, so the applicant learns of the lock only on submit. The message is clear. *Fix
(optional):* disable the select when the item has links, mirroring the manage dialog.

**N8. The audit label is not implemented.** Plan §4.4 optionally suggested labelling
`actor_scope = owner` as 「申請者が紐付け」 in `lib/audit-log-display.ts`. This is
follow-up material.

**N9. Other actions still show the generic error after a race.** The
`subsidy_purchase_rpc_required` mapping exists only in `updateTransactionStatus`.
`updateTransaction` / `deleteTransaction` have the link pre-check helper
(`app/actions.ts:170-192`), but a link created between that pre-check and the write
still returns their generic error. This is rare; mirror the 3-line mapping if wanted.

**N10. `canLinkOwnExpenseToSubsidy` treats a null `transaction_kind` as an expense.**
The column is NOT NULL, so this is harmless. The unit test asserts `null → true`,
whereas the RPC would refuse null. Consider removing the fallback and that test row so
the mirror stays exact.
