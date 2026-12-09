# PR8 spec — current-fiscal-year migration of legacy subsidy items, and flag-on readiness

Date: 2026-12-09. Issue: #90, Option A, design §12 item 8.
Destination: `.claude/docs/plans/subsidy-pr8-spec.md`.
Status: **draft for user decision**. Sections that depend on a decision say so
and give the behaviour for every option. Prepared by read-only inspection of
branch `feat/subsidy-pr8a-migration` at `07db550`; no code, migration, test or
database operation was run, and no remote database was queried.
Review: `.claude/docs/reviews/pr8-spec-review.md` (fix-first) — S1–S3 applied
2026-12-09. Nits N1–N13 are applied or declined in the "Review disposition"
list at the end of §14.
**Decisions (user, 2026-12-09):** Q1 = A, Q2 = A, Q3 = A, Q4 = A, Q5 = A,
Q6 = A, Q7 = A. Q1 was decided after a per-item legacy-vs-linked comparison
(`.claude/logs/pr8/item-comparison.md`, local only, contains prod data).

**TL;DR.** PR8 adds a read-only inventory, a dry-run preview and one RPC,
`convert_subsidy_to_linked`, that moves one current-FY legacy item to
`ledger_mode = 'linked'` and optionally attaches already-filed 経費申請 as its
purchases. It never creates transactions, grants or filings and never changes a
wallet balance. Stages: **8a DB → 8b app → 8c flag-on (operational, user-run)**.
The flag stays `'false'` in every code release; turning it on is a separate,
user-executed production write after the readiness checklist (§13).

---

## Prod inventory (2026-12-09, read-only, FY2026, soft-deleted included, 67 items)

Measured by the main agent via read-only Supabase MCP SELECT of the §4.3 query (2), in the version before the N7/N8
revisions below. `income_delta` / `expenses_delta` / `remaining_delta` are the
sums per class/reason (yen).

| Class | Reason | Items | income_delta | expenses_delta | remaining_delta |
|---|---|---|---|---|---|
| convertible | `approved_no_purchase` | 4 | −63,300 | 0 | −63,300 |
| convertible | `unexecuted_with_candidate` | 1 | 0 | 0 | 0 |
| needs_manual_action | `reimbursement_not_filed` | 10 | 0 | −43,837 | +43,837 |
| not_convertible | `paid_stays_legacy` | 13 | −47,280 | −138,049 | +90,769 |
| not_convertible | `soft_deleted` | 6 | – | – | – |
| not_convertible | `terminal_no_money` | 17 | – | – | – |
| not_convertible | `unexecuted_no_purchase` | 16 | – | – | – |

- The rows add up to 67. No rows at all for `no_money`,
  `inconsistent_legacy_state`, `legacy_fk_transactions`, and for the 領収書受領済
  and 領収書提出済 reasons (`move_back_to_approved`, `submitted_stays_legacy`).
  `no_money` being empty means the four 受付中 items counted in Q1 are all
  among the 6 soft-deleted rows.
- `unexecuted_with_candidate` (1): the candidate matched by name only and the
  item's 実経費額 is 0. A human must confirm it in the preview before any
  conversion; it is not evidence of a real purchase.
- Convertible today: **5 items** (4 + 1). The 10 `reimbursement_not_filed` items
  become convertible only after the member files the 経費申請.
- The deltas on `paid_stays_legacy` are the legacy contribution of items that
  stay legacy, not an effect of PR8 (review N8). The revised query in §4.3 reports
  0 there.
- These counts predate the N7 class change (§4.2, Q5): some of the 4
  `approved_no_purchase` items may move to
  `needs_manual_action:receipt_without_actual` when the revised query is re-run.

---

## 1. Open decisions for the user

Each decision lists options, pros/cons and a recommendation. The rest of the
document implements the recommendation and states what changes under the other
options.

### Q1. Which current-FY legacy items are converted

Prod picture at the end of PR7 (FY2026, soft-deleted rows included in the
counts): 受付中 4, 審査通過 5, 受領済 13, 未執行 27 (10 with 実経費額 > 0,
¥43,837), 却下 18. FY2025 is untouched in every option.

| Option | Behaviour | Pros | Cons |
|---|---|---|---|
| **A. In-flight items + 未執行 on reimbursement (recommended)** | Convert 受付中/受付済/申請中/審査通過 now (領収書受領済 after moving it back to 審査通過). 未執行 is converted only when a reimbursement 経費申請 is attached. 領収書提出済, 受領済, 却下, 申請拒否 stay legacy. | One rule for 予算残 inside the current FY for everything still in progress; in-flight items get 「購入を記録」 and real grants; no fabricated history. | 予算残 of a group drops by 算定額 for each converted 審査通過 item until 支援課's payment is confirmed (the intended new rule, but visible mid-year). 5 conversions to run by hand today (see "Prod inventory"). |
| B. On demand only | Convert only when needed: 未執行 reimbursements, and a 審査通過 item whose applicant needs the new purchase path. Everything else finishes in legacy mode. | Fewest writes; no mid-year change for items that finish legacy. | Two 予算残 rules coexist in the same FY and group for months (legacy 審査通過 counts 算定額 as income, linked does not); members see two different flows for similar items. Finishing a legacy item whose purchase was also filed as an unlinked 経費申請 forces 実経費額 > 0 and double-counts the purchase in 予算残 (see the note below). |
| C. A plus 受領済 | Also convert paid items by creating purchase, filing and received-grant records from legacy amounts. | Every current-FY item on one model. | Fabricates historical money records and wallet effects that never existed in the app (legacy virtual rows have no wallet); wallet reconciliation is issue #67's scope. Not recommended. |

**Recommendation: A.** Under B, nothing in the contract changes; only the
operating procedure (§13 step 8c-4) lists fewer items. C is not specified.

Notes on Q1 (review N11):

- **Deviation from the design.** Design §9 step 4
  (`.claude/docs/plans/subsidy-ledger-design.md:406-414`) says 領収書提出済 items
  "lock first" (that is, convert with the lock) and 受領済 items stay legacy
  until the real payment is confirmed. Option A keeps 提出済 legacy, which
  deviates from that step. Production impact is nil: FY2026 has 0 live
  領収書提出済 items.
- **Alternative for 未執行 reimbursements.** The existing tape-measure procedure
  (file an ordinary 経費申請 and set the item's 実経費額 to 0,
  `.claude/STATE.md:279,281`) needs no conversion. It was considered and stays
  available as the no-migration path if 会計 prefers it for the 10
  `reimbursement_not_filed` items.
- **Conversion count.** An earlier estimate of "about 9 conversions" came from
  status counts that include soft-deleted rows. The measured number is 5
  convertible items today (4 `approved_no_purchase` + 1
  `unexecuted_with_candidate`); the 10 未執行 reimbursements add to it only once
  filed. See "Prod inventory".
- Item deletion: a converted 受付中 item can still be hard-deleted by its
  applicant (the conversion record keeps no foreign key, §5.2). Today there are
  no live 受付中 items.
- **Double count when a legacy item finishes legacy (option B con).** The
  legacy budget formula hides only transactions that carry the legacy FK
  `transactions.subsidy_item_id`
  (`supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:40-58`;
  `lib/ledger-subsidy.ts` `hidesLegacyFkTransactions`). An ordinary 経費申請
  filed for the same purchase has no FK, so it is not hidden: finishing the
  item in legacy mode needs 実経費額 > 0 (the legacy virtual expense) and the
  group's 予算残 then counts the purchase twice (virtual expense plus the real
  経費申請). Conversion with the 経費申請 attached is the only path that removes
  the virtual row. Prod example: the three 二足ロボ班 KHR-3HV items share one
  ¥186,450 経費申請. The inventory flags such cases on 受領済 / 提出済 items as
  `possible_double_count` (§4.3, §6); that flag is informational and is not a
  conversion path.

### Q2. Flag-on and conversion order; who flips the flag

| Option | Behaviour | Pros | Cons |
|---|---|---|---|
| **A. Flag on first, then convert (recommended)** | PR8 code ships with the flag `'false'`. After §13, the user flips the flag in prod; 会計 then converts items. Execution of `convert_subsidy_to_linked` requires the flag; dry-run/preview works with the flag off. | Keeps PR5's contract "link creation requires the flag" without an exception; turning the flag off also stops conversions. Converted 審査通過 items can record purchases immediately. | Short mixed period (minutes to days) where new items are linked and in-flight items are still legacy. |
| B. Convert first, then flag on | The RPC does not check the flag. | All conversions can be rehearsed in prod before anyone sees the new flow. | A converted 審査通過 item cannot record purchases (`record_subsidy_purchase` requires the flag) until the flip; needs an explicit exception to PR5's flag contract. |
| C. Flip the flag inside a PR8 migration | Deploy writes `'true'`. | No manual SQL step. | A deploy changes production behaviour for all members without a separate go decision; rollback means another migration. Not recommended. |

**Recommendation: A.** Under B, remove the flag check from execution in §7.3 and
add a test that conversion works with the flag off.

### Q3. One receipt covering several legacy items

| Option | Behaviour | Pros | Cons |
|---|---|---|---|
| **A. One item per call (recommended)** | Each call converts one item and adds one allocation per attached 経費申請. A shared receipt is attached by successive conversions while it is pending or approved. | Matches design §8 ("one by one"); simplest locking and preview. | If the shared 経費申請 is already 返金済 (refunded) before the second conversion, PR5 Q1 = A blocks the second allocation (consult). Procedure: convert every item on a receipt before reimbursing it. |
| B. Several items of one group per call | One call converts N items and allocates shared receipts atomically. | Shared refunded receipts work; one preview for the receipt. | Larger contract, preview and test matrix; diverges from the design signature. |

**Recommendation: A**, with the procedure written into the manual. Prod has no
attached receipts today, and the 未執行 reimbursements are still to be filed, so
the order is under 会計's control.

### Q4. Undo of a conversion

| Option | Behaviour | Pros | Cons |
|---|---|---|---|
| **A. No undo (recommended)** | Conversion is one-way. Mistakes are fixed with existing linked operations (purchase edit/delete, PR6 admin correction, status changes). | No new write path back to legacy formulas; S6 already forbids linked → legacy once links exist. | A conversion done by mistake cannot restore the legacy 予算残 display. |
| B. Admin-only revert | `revert_subsidy_conversion` while the item has no links and no version change since conversion. | Recovers a pure mistake on a no-money item. | Extra RPC, audit and tests for a case the dry-run preview already guards; the reverted item's history spans two models. |

**Recommendation: A.**

### Q5. 審査通過 item with 実経費額 > 0 but no 経費申請 to attach

| Option | Behaviour | Pros | Cons |
|---|---|---|---|
| **A. Block until a 経費申請 is attached (recommended)** | Blocker `subsidy_conversion_purchase_required`. Action: the member files the purchase as an ordinary 経費申請 (or 会計 corrects 実経費額 to 0 if nothing was bought yet), then convert with it attached. | The group's expenses never silently drop. | One extra step for these items. |
| B. Allow with acknowledgement | Conversion removes the virtual expense; the purchase is recorded later with 「購入を記録」. | Fewer steps. | Expenses and 予算残 are wrong until the purchase is recorded, and nothing forces it to be recorded. |

**Recommendation: A.** 未執行 items always need an attached 経費申請 (otherwise
there is nothing to convert), regardless of Q5.

Additional cases under Q5:

- **Item receipt but 実経費額 0/null (review N7).** A legacy 審査通過 item with
  an item receipt and 実経費額 0/null would be `approved_no_purchase`
  (attachment optional). Its purchase was never counted, so nothing "drops", but
  after conversion the item receipt is reference-only and nothing forces the
  purchase to be recorded: the harm Q5 = A guards against. Such rows exist
  (`.claude/STATE.md:269`, "2 have a receipt file but actual 0", for 未執行).
  Under Q5 = A this is a new class, `needs_manual_action:receipt_without_actual`
  (§4.2, §4.3, §5.3), with the same blocker `subsidy_conversion_purchase_required`
  at execution (§7.5): file the 経費申請 and attach it, or correct the item
  (enter 実経費額, then the normal Q5 case applies). Under Q5 = B it converts
  with acknowledgement like the other cases.
- **Double-count window (review N12).** Option A creates a new pending 経費申請
  for a purchase that legacy already counted as a virtual expense. Between the
  member filing it and the conversion, the group shows both (virtual 支出 and
  申請中). Runbook: convert immediately after the member files.
- **Wallet effect (review N12).** Legacy virtual rows have no wallet. When the
  attached 経費申請 is later reimbursed, a wallet movement appears that the
  legacy display never had. This is expected; the conversion itself changes no
  wallet.

### Q6. Open PR7 nits

Only the nits still open on `.claude/STATE.md` are in scope: 7b N3/N5/N7 and
7c N2/N3. 7c N1 and N4 were fixed in commit `81be1d5` and are not part of PR8.

| Option | Pros | Cons |
|---|---|---|
| **A. Absorb all (recommended):** 7c N2 as a `COMMENT ON FUNCTION` in 8a (no existing test file is touched); 7b N3/N5/N7 and 7c N3 in 8b | Closes the list before flag-on; each is small and isolated. | Slightly larger 8b diff. |
| B. Defer to a follow-up issue | Smaller PR8. | Flag goes on with known rough edges (generic error on stale acknowledgement, orphaned uploads, unfilable candidates). |

**Recommendation: A.** Details in §14.

### Q7. Staging rehearsal of flag-on

| Option | Pros | Cons |
|---|---|---|
| **A. Rehearse on staging (recommended):** the user flips the staging flag, converts a few staging items through the UI, runs §12.5 queries, flips back if needed | Exercises the real deploy, RLS and data on a remote DB before prod. | A user-run remote write on staging; staging data diverges from prod. If the staging flag is left `'true'`, staging stops mirroring prod for later releases until the prod flip. |
| B. Local only | No remote writes. | First real flag-on happens in prod. |

**Recommendation: A.**

---

## 2. Authority, scope and assumptions

### 2.1 Binding inputs (not reopened)

1. RPCs: `SECURITY DEFINER`, `SET search_path = ''`, EXECUTE to `authenticated`
   only, audit row in the same transaction; conflicts raise SQLSTATE `55000`,
   never class 40; lock transactions by id, then items by id.
2. PR5 Q4 = C: no proportional or expected grant; only amounts 支援課 confirms.
3. One 会計/admin confirmation suffices; default grant wallet 口座.
4. Legacy 未執行 rows (`[未執行] 品名`) are display-only; reimbursement goes
   through PR5 linking plus PR8 conversion (`.claude/STATE.md:281`).
5. Design §0 decision 7: past FYs untouched; current-FY items converted one by
   one after a preview.
6. PR5 Q1 = A (refunded purchase never edited in place; first attachment of an
   unlinked refunded expense allowed), Q2 = A (links only to 審査通過).
7. PR6 S1 = A: a linked item with active links cannot be soft-deleted.
8. Production data writes are done by the user. Deploys add schema and code
   only; business rows change only when a human runs an RPC in the UI or the
   user runs SQL.
9. All user-facing text is Japanese; this spec is English.

### 2.2 In scope

- Read-only inventory SQL (prod, user-run) and an RLS-bound inventory RPC.
- `convert_subsidy_to_linked` with dry-run, binding report delta, transactional
  audit and an append-only conversion record.
- 8b: conversion screen and preview dialog for 会計/admin, linked-item fixes in
  the manager edit dialog, audit labels, manuals, absorbed nits.
- 8c: flag-on readiness checklist, user-run flip, operating procedure for
  conversions, prod verification queries.

### 2.3 Non-goals

| Item | Owner |
|---|---|
| Past-FY items, including FY2025 | Never converted (design §9.5). |
| 領収書提出済 / 受領済 legacy items | Finish in legacy mode (Q1). |
| Legacy `transactions.subsidy_item_id` rows | Inventory reports them; no conversion (prod: 4 rows, all FY2025). |
| Creating transactions, grants or filings during conversion | Not done; money is only ever recorded by PR5/PR7 operations. |
| Wallet reconciliation and cumulative balances | Issue #67. |
| Ledger total / status aggregation defects | Separate issue (design §4). |
| linked → legacy revert | Not provided (Q4 = A). |

### 2.4 Assumptions decided here

- The current FY is the single `fiscal_years` row with `is_current = true`
  (FY2026 today). Conversion is refused for every other FY, admin included.
- 会計 and admin may convert (same as `link_existing_subsidy_purchase`). A
  reason is always required; the UI prefills an editable default.
- Legacy columns `actual_amount`, `receipt_url`, `receipt_date` stay unchanged
  on the converted row (history). Linked code already ignores them for amounts;
  8b hides them in the manager edit dialog for linked items (§10.3).
- A converted item keeps its `status`, `approved_amount`, `requested_amount`,
  group, applicant and FY. Only `ledger_mode`, and `purchase_revision` when a
  purchase is attached, change (plus DB-managed `version`, `updated_at`).
- An attached 経費申請 keeps amount, date, wallet, receipt, creator, approval
  state and approver. Only `subsidy_purchase_revision` (one version bump)
  changes, exactly as `link_existing_subsidy_purchase` does.

---

## 3. Current-state findings

| Finding | Evidence | Consequence for PR8 |
|---|---|---|
| Every pre-PR4 item is `legacy_virtual`; column default is `legacy_virtual`. | `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:17-31` | Conversion is an UPDATE of `ledger_mode`. |
| Data API inserts take `ledger_mode` from the flag; trusted callers may change mode (S3); linked → legacy with links is refused (S6). | same file `:775-798`, `:816-823` | The definer RPC may flip the mode; the reverse stays blocked. |
| The only item insert path is the user client. | `app/(authenticated)/subsidies/actions.ts:97` | After flag-on every new item is linked; no service-role insert keeps `legacy_virtual`. |
| A link requires a live `linked` item, matching groups, no legacy FK on the transaction, one role per transaction, allocation ≤ |amount|. Checked at commit. | same file `:538-647`, `:678-692` | Conversion must flip the mode before or in the same transaction as the link insert, and refuse items with legacy FK rows. |
| T1 refuses a legacy FK pointing at a linked item only on transaction INSERT/UPDATE. | same file `:435-455` | An item with existing FK rows must not be converted (blocker). No app code writes `transactions.subsidy_item_id` (grep of `app/`, `lib/`, `components/`). |
| Legacy budget formula: virtual expense = `actual_amount` when > 0 (statuses V/C/S/D/U); virtual income = `approved_amount` when > 0 and status ≠ U; FK transactions of those items hidden. Linked items produce no virtual rows. | `supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:31-73`; `lib/ledger-subsidy.ts:53-57`, `:116-156` | The report delta of a conversion is exactly the removal of these two virtual rows. No reader code changes. |
| Virtual rows carry no wallet. | `lib/ledger-subsidy.ts:60-108` (no `financial_account_id`) | Per-wallet balances never change on conversion. |
| `get_budget_usage` raises when `auth.uid()` is null. | `20261208110000_…:21-23` | Prod verification cannot call it from the SQL Editor; §12 uses direct read-only queries instead. |
| 予算残 = 予算額 + 繰入金 + 収入 − (支出 + 申請中). | `app/(authenticated)/budget/page.tsx:229-231` | `remaining_delta = income_delta − expenses_delta − pending_delta`. |
| `link_existing_subsidy_purchase` attaches only to linked 審査通過 items, requires the flag, a receipt, a pending or confirmed expense, no grant role, and refuses changes to an already-linked refunded expense. | `supabase/migrations/20261208140000_subsidy_pr5_purchase_rpcs.sql:1314-1479` (`:1346`, `:1379-1394`, `:1421`), `:807-829` | Converted 審査通過 items can also be linked afterwards with this RPC. 未執行 items can only get their reimbursement attached inside the conversion. |
| Legacy branch of `set_subsidy_status` dispatches on an unlocked read and re-checks `ledger_mode` under the item lock (`55000`). Body kept by 7a's in-place patch. | `supabase/migrations/20261208170000_subsidy_pr6_linked_item_guards.sql:274-298` | A status change racing a conversion fails cleanly. |
| `soft_delete_subsidy_item` locks the item `FOR UPDATE`. | same file `:165-169` | Serialises with conversion. |
| PR5c, 6a, 6c and 7c migrations abort if the flag is not `'false'`. | `20261208150000_…:252`, `20261208160000_…:28`, `20261208170000_…:43`, `:704`, `20261208190000_…:38`, `:186` | Already applied, so harmless; but no migration written after flag-on may copy this assertion. |
| The manager edit dialog shows 算定額, 実経費額, 受領日 and 領収書 for every item and sends them on save. | `app/(authenticated)/subsidies/manage/_components/manage-edit-dialog.tsx:333-347`; `manage/client-page.tsx:381-387` | For linked items S4 (`…pr4_link_foundation.sql:800-808`) refuses changes to these fields with a raw error. Must be fixed before linked items exist in prod (§10.3). |
| The flag is read server-side, fail-closed; there is no admin UI for `system_config`. | `lib/system-config.ts:42-52` | The flip is a user-run SQL write (§13). |

---

## 4. Data inventory

### 4.1 Definitions

**Legacy virtual contribution** of a live `legacy_virtual` item in FY `y`,
group `g` = item group (no FK rows, see blockers):

```text
virtual_expense = actual_amount   if status ∈ {approved, receipt_received, receipt_submitted, paid, unexecuted}
                                  and COALESCE(actual_amount,0) > 0, else 0
virtual_income  = approved_amount if status ∈ {approved, receipt_received, receipt_submitted, paid}
                                  and COALESCE(approved_amount,0) > 0, else 0
```

**Report delta of a conversion** (FY = item FY, group = item group):

```text
expenses_delta  = -virtual_expense
pending_delta   = 0
income_delta    = -virtual_income
remaining_delta = income_delta - expenses_delta - pending_delta
wallet deltas   = none (always)
```

Attaching an existing 経費申請 adds no delta: it is already counted once as an
ordinary transaction, in its own FY, by its own approval state. When a virtual
expense existed, attaching ends the double count.

**Candidate 経費申請** for an item (inventory hint only; the dry-run validates
the transactions actually selected): live expense, `amount < 0`, no transfer, no
legacy FK, same group as the item, nonblank receipt, approval `pending`,
`approved`, `refunded` (or legacy `accepted`/`receipt_received` with approver
and time), no grant link, not refunded-and-already-linked, unallocated capacity
> 0, and either `abs(amount) = actual_amount` (when > 0) or the description
contains the item name.

### 4.2 Classification

Evaluated in this order; the first match wins. The statuses that stay legacy
(rows 4–6) are classified before `legacy_fk_transactions` (row 7): a legacy FK
row on a 領収書提出済 / 受領済 item is the legacy mechanism working as designed
(`get_budget_usage` hides FK rows of executed items, `hidden_fk_items`), so it
must not turn a finished item into `needs_manual_action` (coordinator decision
2026-12-09: a prod double count may be fixed by setting the FK on one refunded
経費申請 of a 受領済 legacy item). FK rows block only statuses that can be
converted.

| # | Class | Reason code | Condition | Action |
|---|---|---|---|---|
| 1 | not_convertible | `soft_deleted` | `deleted_at IS NOT NULL` | none |
| 2 | not_convertible | `already_linked` | `ledger_mode = 'linked'` | none |
| 3 | needs_manual_action | `inconsistent_legacy_state` | legacy item with `filing_locked`, any link or any filing row | investigate (expected 0 rows) |
| 4 | not_convertible | `submitted_stays_legacy` | 領収書提出済 | finish in legacy mode |
| 5 | not_convertible | `paid_stays_legacy` | 受領済 | none (Q1) |
| 6 | not_convertible | `terminal_no_money` | 却下 / 申請拒否 | none; if reopened later, re-run the inventory |
| 7 | needs_manual_action | `legacy_fk_transactions` | any `transactions.subsidy_item_id = item` (only reached by statuses that can be converted; rows 4–6 come first) | investigate; no conversion in PR8 |
| 8 | convertible | `no_money` | status 受付中/受付済/申請中 | convert; no 経費申請 may be attached |
| 9 | needs_manual_action | `approved_amount_missing` | 審査通過 and `COALESCE(approved_amount,0) <= 0` | enter 算定額 in the edit dialog, then convert |
| 10 | needs_manual_action | `receipt_without_actual` | 審査通過, 実経費額 0/null, item receipt present, no candidate / no attached 経費申請 (Q5, review N7) | file the 経費申請 and attach it, or correct the item (enter 実経費額), then convert |
| 11 | convertible | `approved_no_purchase` | 審査通過, 実経費額 0/null, and not row 10 (no item receipt, or a candidate / attached 経費申請 exists) | convert; attaching is optional |
| 12 | convertible | `approved_with_candidate` | 審査通過, 実経費額 > 0, ≥ 1 candidate | convert with the matching 経費申請 attached |
| 13 | needs_manual_action | `purchase_not_filed` | 審査通過, 実経費額 > 0, no candidate | Q5 = A: file the 経費申請 (or correct 実経費額 to 0), then convert |
| 14 | needs_manual_action | `move_back_to_approved` | 領収書受領済 | move back to 審査通過 (legacy, warn), then convert |
| 15 | convertible | `unexecuted_with_candidate` | 未執行, ≥ 1 candidate | convert with the reimbursement 経費申請 attached |
| 16 | needs_manual_action | `reimbursement_not_filed` | 未執行, 実経費額 > 0, no candidate | only if the member is to be reimbursed: file the 経費申請, then convert. Otherwise leave as is (display-only, already correct). |
| 17 | not_convertible | `unexecuted_no_purchase` | 未執行, 実経費額 0/null, no candidate | none |
| 18 | needs_manual_action | `unknown_status` | anything else | investigate |

A conversion row (§5.2) can only carry the classification of a convertible
reason (`no_money`, `approved_no_purchase`, `approved_with_candidate`,
`unexecuted_with_candidate`).

**`possible_double_count` flag (informational).** A live `legacy_virtual` item
in 領収書提出済 or 受領済 (`submitted_stays_legacy`, `paid_stays_legacy`) with
≥ 1 candidate 経費申請 (§4.1) is flagged `possible_double_count = true`: the
purchase may be counted twice in 予算残, once as the legacy virtual expense and
once as the unlinked 経費申請 (Q1 notes). The flag does not change the class or
reason and is not a conversion path (these items stay legacy under Q1 = A and
the RPC refuses them); it tells 会計 to check the 経費申請 by hand.

### 4.3 Exact read-only inventory SQL (prod, user-run, before 8a)

Runs in the SQL Editor as `postgres` (RLS bypassed). SELECT only; uses no PR8
object, so it can run today.

```sql
-- PR8 inventory (read-only). Current fiscal year only, soft-deleted rows included.
WITH current_fy AS (
  SELECT fy.year
  FROM public.fiscal_years AS fy
  WHERE fy.is_current IS TRUE
),
item_facts AS (
  SELECT
    si.id,
    si.name,
    si.status::text AS status,
    si.ledger_mode,
    si.deleted_at,
    si.filing_locked,
    si.accounting_group_id,
    ag.name AS group_name,
    si.fiscal_year_id,
    si.requested_amount,
    si.approved_amount,
    COALESCE(si.actual_amount, 0) AS actual_amount,
    NULLIF(pg_catalog.btrim(COALESCE(si.receipt_url, '')), '') IS NOT NULL AS has_item_receipt,
    (SELECT count(*) FROM public.transactions AS t
      WHERE t.subsidy_item_id = si.id) AS legacy_fk_tx_count,
    (SELECT count(*) FROM public.subsidy_item_links AS l
      WHERE l.subsidy_item_id = si.id) AS link_count,
    (SELECT count(*) FROM public.subsidy_item_filings AS f
      WHERE f.subsidy_item_id = si.id) AS filing_count,
    (
      SELECT count(*)
      FROM public.transactions AS t
      WHERE t.accounting_group_id = si.accounting_group_id
        AND t.deleted_at IS NULL
        AND t.transaction_kind = 'expense'
        AND t.amount < 0
        AND t.transfer_id IS NULL
        AND t.subsidy_item_id IS NULL
        AND NULLIF(pg_catalog.btrim(COALESCE(t.receipt_url, '')), '') IS NOT NULL
        AND (
          t.approval_status IN ('pending', 'approved', 'refunded')
          OR (t.approval_status IN ('accepted', 'receipt_received')
              AND t.approved_by IS NOT NULL AND t.approved_at IS NOT NULL)
        )
        AND NOT EXISTS (
          SELECT 1 FROM public.subsidy_item_links AS gl
          WHERE gl.transaction_id = t.id AND gl.role = 'grant'
        )
        AND NOT (
          t.approval_status = 'refunded'
          AND EXISTS (SELECT 1 FROM public.subsidy_item_links AS pl
                      WHERE pl.transaction_id = t.id)
        )
        AND pg_catalog.abs(t.amount::bigint) > COALESCE((
          SELECT sum(pl.allocated_amount)::bigint
          FROM public.subsidy_item_links AS pl
          WHERE pl.transaction_id = t.id AND pl.role = 'purchase'
        ), 0)
        AND (
          (COALESCE(si.actual_amount, 0) > 0
            AND pg_catalog.abs(t.amount::bigint) = si.actual_amount)
          OR (pg_catalog.char_length(pg_catalog.btrim(si.name)) > 0
            AND pg_catalog.strpos(t.description, pg_catalog.btrim(si.name)) > 0)
        )
    ) AS candidate_count
  FROM public.subsidy_items AS si
  LEFT JOIN public.accounting_groups AS ag ON ag.id = si.accounting_group_id
  WHERE si.fiscal_year_id IN (SELECT year FROM current_fy)
),
classified AS (
  SELECT f.*,
    CASE
      WHEN f.deleted_at IS NOT NULL THEN 'not_convertible:soft_deleted'
      WHEN f.ledger_mode = 'linked' THEN 'not_convertible:already_linked'
      WHEN f.filing_locked OR f.link_count > 0 OR f.filing_count > 0
        THEN 'needs_manual_action:inconsistent_legacy_state'
      WHEN f.status = 'receipt_submitted' THEN 'not_convertible:submitted_stays_legacy'
      WHEN f.status = 'paid' THEN 'not_convertible:paid_stays_legacy'
      WHEN f.status IN ('rejected', 'application_rejected')
        THEN 'not_convertible:terminal_no_money'
      WHEN f.legacy_fk_tx_count > 0 THEN 'needs_manual_action:legacy_fk_transactions'
      WHEN f.status IN ('pending', 'accounting_received', 'application_in_progress')
        THEN 'convertible:no_money'
      WHEN f.status = 'approved' AND COALESCE(f.approved_amount, 0) <= 0
        THEN 'needs_manual_action:approved_amount_missing'
      WHEN f.status = 'approved' AND f.actual_amount = 0
        AND f.has_item_receipt AND f.candidate_count = 0
        THEN 'needs_manual_action:receipt_without_actual'
      WHEN f.status = 'approved' AND f.actual_amount = 0
        THEN 'convertible:approved_no_purchase'
      WHEN f.status = 'approved' AND f.candidate_count > 0
        THEN 'convertible:approved_with_candidate'
      WHEN f.status = 'approved' THEN 'needs_manual_action:purchase_not_filed'
      WHEN f.status = 'receipt_received' THEN 'needs_manual_action:move_back_to_approved'
      WHEN f.status = 'unexecuted' AND f.candidate_count > 0
        THEN 'convertible:unexecuted_with_candidate'
      WHEN f.status = 'unexecuted' AND f.actual_amount > 0
        THEN 'needs_manual_action:reimbursement_not_filed'
      WHEN f.status = 'unexecuted' THEN 'not_convertible:unexecuted_no_purchase'
      ELSE 'needs_manual_action:unknown_status'
    END AS classification,
    -- Informational (§4.2): a finished legacy item that may be double-counted
    -- with an unlinked 経費申請. Not a conversion path.
    (f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
      AND f.status IN ('receipt_submitted', 'paid')
      AND f.candidate_count > 0) AS possible_double_count,
    -- Deltas are reported only for statuses PR8 can convert (convertible or
    -- needs_manual_action). 領収書提出済 / 受領済 stay legacy and keep counting
    -- in legacy mode, so their delta is 0 here (review N8); their legacy
    -- contribution is still given by the §4.1 formula.
    CASE
      WHEN f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
        AND f.status IN ('approved', 'receipt_received', 'unexecuted')
        AND f.actual_amount > 0
      THEN -f.actual_amount::bigint ELSE 0
    END AS expenses_delta,
    CASE
      WHEN f.ledger_mode = 'legacy_virtual' AND f.deleted_at IS NULL
        AND f.status IN ('approved', 'receipt_received')
        AND COALESCE(f.approved_amount, 0) > 0
      THEN -f.approved_amount::bigint ELSE 0
    END AS income_delta
  FROM item_facts AS f
)
-- (1) Detail
SELECT
  pg_catalog.split_part(c.classification, ':', 1) AS class,
  pg_catalog.split_part(c.classification, ':', 2) AS reason,
  c.group_name, c.name, c.id, c.status,
  c.requested_amount, c.approved_amount, c.actual_amount,
  c.has_item_receipt, c.candidate_count, c.legacy_fk_tx_count,
  c.possible_double_count,
  c.expenses_delta, c.income_delta,
  c.income_delta - c.expenses_delta AS remaining_delta
FROM classified AS c
ORDER BY class, reason, c.group_name, c.name;
```

Summary: replace the final SELECT `(1)` with

```sql
-- (2) Counts and deltas per class/reason/status
SELECT
  pg_catalog.split_part(c.classification, ':', 1) AS class,
  pg_catalog.split_part(c.classification, ':', 2) AS reason,
  c.status,
  count(*) AS items,
  count(*) FILTER (WHERE c.possible_double_count) AS possible_double_count,
  sum(c.expenses_delta) AS expenses_delta,
  sum(c.income_delta) AS income_delta,
  sum(c.income_delta - c.expenses_delta) AS remaining_delta
FROM classified AS c
GROUP BY 1, 2, 3
ORDER BY 1, 2, 3;
```

and per group, if every convertible item were converted:

```sql
-- (3) Effect per accounting group (convertible rows only)
SELECT c.group_name, count(*) AS items,
  sum(c.expenses_delta) AS expenses_delta,
  sum(c.income_delta) AS income_delta,
  sum(c.income_delta - c.expenses_delta) AS remaining_delta
FROM classified AS c
WHERE c.classification LIKE 'convertible:%'
GROUP BY c.group_name
ORDER BY c.group_name;
```

Expected picture (to be confirmed by the run; see "Prod inventory" for the
2026-12-09 measurement): live 受付中 → `no_money`; 審査通過 → `approved_*` or
`receipt_without_actual`; 受領済 → `paid_stays_legacy`; 却下 →
`terminal_no_money`; 未執行 → mostly `reimbursement_not_filed` (10 with
実経費額 > 0) or `unexecuted_no_purchase`; 0 rows under
`inconsistent_legacy_state` and `legacy_fk_transactions`. Soft-deleted rows all
move to `soft_deleted` regardless of status, so a status can show fewer items
than the raw count (for example 受領済 fewer than 13 if any of them is
soft-deleted); (2) is grouped by status so it reconciles with the Q1 counts.
Deltas outside convertible/needs_manual_action rows are 0 by construction
(review N8). Any other result is investigated before 8c.

The 8a inventory RPC (§6) and the conversion dry-run (§7) implement the same
rules through one private classifier; a pgTAP test runs this exact SQL against
fixtures and compares it with the RPC output (§11.1).

---

## 5. Data model — 8a

### 5.1 Migration

`supabase/migrations/20261209100000_subsidy_pr8_conversion.sql` (move forward if
another lands first). Explicit `BEGIN`/`COMMIT`. Asserts the flag is exactly
`'false'` at apply time (consistent with PR5–7; valid because 8a ships before
the flip). Changes no business row, no existing function body and no existing
trigger. Released migrations are not edited. 8a does not modify any existing
test file or existing migration.

Contents: conversion table, private classifier and contribution helpers,
`public.get_subsidy_conversion_inventory()`,
`public.convert_subsidy_to_linked(...)`, ACLs, the post-condition `DO` block,
and the 7c N2 `COMMENT ON FUNCTION` statement (Q6).

Post-condition `DO` block (PR6c/7a/7c pattern, `20261208170000_…:694-700`,
`20261208190000_…:183-188`), run last in the migration:

- catalog checks (signatures, owners, ACLs, RLS, triggers);
- re-assert the flag is exactly `'false'` at the end of the migration;
- assert no business state changed: 0 rows in `subsidy_item_conversions`, and the
  `subsidy_items` count per `ledger_mode` equals the distribution captured at the
  start of the same migration (PR7 precedent `20261208180000_…:1281-1283`). The
  block compares before/after instead of asserting an absolute "0 linked items"
  so that a staging database that already holds linked items from earlier tests
  still deploys.

A post-flip fix-forward migration must not copy these assertions.

### 5.2 `public.subsidy_item_conversions`

Append-only record of each conversion; the table is the migration ledger used
by the UI (「移行済み」) and by prod verification.

```sql
CREATE TABLE public.subsidy_item_conversions (
  id                    uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  subsidy_item_id       uuid NOT NULL UNIQUE,   -- plain identifier, no FK (see below)
  schema_version        smallint NOT NULL DEFAULT 1 CHECK (schema_version = 1),
  converted_by          uuid NOT NULL REFERENCES public.profiles(id),
  converted_at          timestamptz NOT NULL DEFAULT now(),
  reason                text NOT NULL
                          CHECK (char_length(btrim(reason)) BETWEEN 1 AND 1000),
  classification        text NOT NULL           -- convertible reason code from §4.2
                          CHECK (classification IN ('no_money', 'approved_no_purchase',
                            'approved_with_candidate', 'unexecuted_with_candidate')),
  item_before           jsonb NOT NULL CHECK (jsonb_typeof(item_before) = 'object'),
  item_version_after    integer NOT NULL CHECK (item_version_after > 0),
  legacy_virtual        jsonb NOT NULL          -- {virtual_expense, virtual_income}
                          CHECK (jsonb_typeof(legacy_virtual) = 'object'),
  attached_transactions jsonb NOT NULL DEFAULT '[]'::jsonb
                          CHECK (jsonb_typeof(attached_transactions) = 'array'),
  report_delta          jsonb NOT NULL          -- §7.6 shape
                          CHECK (jsonb_typeof(report_delta) = 'object'),
  operation_id          uuid NOT NULL UNIQUE    -- equals the db_rpc audit row
);
```

- `subsidy_item_id` has **no foreign key** (review S1). Applicants hard-delete
  their own 受付中 items (`app/(authenticated)/subsidies/actions.ts:366-376`,
  policy `20261022140000_add_subsidy_items_delete_own_pending.sql:19-26`), and a
  converted 受付中 item carries no links or filings, so a `RESTRICT` FK would be
  its only blocker and the delete would fail with `23503`. The column is a plain
  `uuid NOT NULL UNIQUE`, the same model as `audit_logs.record_id`: the
  conversion record and its `db_rpc` audit row outlive a later hard delete of the
  item. Consumers (UI, V2) therefore join with a LEFT JOIN and must tolerate a
  missing item.
- `UNIQUE (subsidy_item_id)`: at most one conversion per item (Q4 = A). Under
  Q4 = B replace it with `conversion_no` like filings.
- `item_before` = `to_jsonb` of the locked legacy row. It may contain an item
  receipt path; the same path stays on the item row, so retention is unchanged
  and `claim_receipt_cleanup` needs no change.
- Owner `postgres`. `REVOKE ALL FROM PUBLIC, anon, authenticated,
  service_role`; `GRANT SELECT TO authenticated`. RLS on, policies copied from
  `subsidy_item_filings`: select when `public.is_accounting_or_admin() AND NOT
  public.is_tier7()`, plus restrictive visibility and temp-password gates.
- Trigger `subsidy_item_conversions_immutable` BEFORE UPDATE OR DELETE raises
  `42501 subsidy_conversion_immutable` for every caller. A second statement-level
  BEFORE TRUNCATE trigger raises the same error (copied from the filings table,
  `20261208160000_…:106-108`): "no TRUNCATE grant" does not stop the owner.
- No row-audit trigger (closed allowlist in `private.audit_row_change`); each
  row is paired with the `db_rpc` audit row of the same `operation_id`.

No column is added to `subsidy_items` or `transactions`.

### 5.3 Private helpers

| Helper | Kind | Purpose |
|---|---|---|
| `private.subsidy_legacy_virtual_contribution(p_status subsidy_status, p_actual integer, p_approved integer)` → `(virtual_expense bigint, virtual_income bigint)` | IMMUTABLE, invoker | §4.1, one source for RPC, inventory and tests. |
| `private.subsidy_conversion_classify(p_status, p_ledger_mode, p_deleted boolean, p_filing_locked boolean, p_link_count bigint, p_filing_count bigint, p_fk_count bigint, p_approved integer, p_actual integer, p_has_item_receipt boolean, p_has_purchase boolean)` → `(class text, reason text)` | IMMUTABLE, invoker | §4.2. `p_has_purchase` = candidate exists (inventory) or ≥ 1 verified transaction supplied (RPC). `p_has_item_receipt` drives `receipt_without_actual`. |
| `private.subsidy_conversion_audit(...)` | invoker | One `db_rpc` row, table `subsidy_items`, record id = item id. |

All owner `postgres`, `search_path = ''`. The audit helper has no EXECUTE for
API roles (called only from the owner-executed RPC body). The two IMMUTABLE
helpers read no table and get EXECUTE for `authenticated` only, because the
invoker inventory RPC (§6) calls them as the caller.

---

## 6. Inventory RPC — `public.get_subsidy_conversion_inventory()`

```sql
public.get_subsidy_conversion_inventory() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY INVOKER SET search_path = ''
```

- **Invoker**, so every read goes through the caller's RLS: no definer read
  endpoint exposes hidden transactions (PR7 §8.4 rule).
- EXECUTE: `authenticated` only. Inside: authenticated, not password-pending,
  not Tier 7, `is_accounting_or_admin()`; else `42501
  subsidy_conversion_permission_denied`.
- **Visibility of soft-deleted rows (review S3).** Because the RPC is `SECURITY
  INVOKER`, soft-deleted `subsidy_items` rows are visible under RLS to **admin
  only** (permissive policy requires `deleted_at IS NULL`; the restrictive policy
  admits deleted rows only under `is_admin()`,
  `20261204180000_enforce_read_visibility.sql:311-327`). Soft-deleted legacy FK
  rows on `transactions` are likewise hidden from 会計 (`:287-291`). So for
  admin the RPC counts soft-deleted items (class `soft_deleted`); for 会計 they
  are absent and `soft_deleted` does not appear in the summary. The 8b screen
  labels the summary 「削除済みは管理者のみ表示」. The RPC is not made
  `SECURITY DEFINER` to work around this. The §4.3 query runs as `postgres`
  (RLS bypassed) and always sees them.
- Reads current-FY items (live always; soft-deleted for admin only; counted only), applies §4.2 via
  the private classifier, and lists up to 20 candidates per item that the
  caller can read: `{transaction_id, version, date, amount (abs), approval_status,
  description, created_by, receipt_present, unallocated_amount,
  exact_amount_match, name_match}`.
- Takes no locks and writes nothing. It is advisory: an RLS-hidden FK row or
  link could make an item look convertible; the conversion dry-run (definer)
  is authoritative.

Result (`schema_version` 1):

```json
{
  "schema_version": 1,
  "fiscal_year_id": 2026,
  "flag_enabled": false,
  "summary": [{"class": "convertible", "reason": "no_money", "items": 4}],
  "items": [{
    "id": "uuid", "name": "...", "status": "approved", "version": 3,
    "accounting_group_id": "uuid", "applicant_id": "uuid",
    "requested_amount": 12000, "approved_amount": 10000, "actual_amount": 0,
    "has_item_receipt": false, "deleted": false,
    "class": "convertible", "reason": "approved_no_purchase",
    "possible_double_count": false,
    "report_delta": {"expenses": 0, "pending": 0, "income": -10000, "remaining": -10000},
    "candidates": []
  }]
}
```

Soft-deleted items appear only for admin, and then only with `id`, `deleted:
true`, class and reason.

`possible_double_count` is the §4.2 informational flag: `true` for a live legacy
領収書提出済 / 受領済 item with ≥ 1 candidate the caller can read (its
candidates are listed like any other item's). It never changes class, reason or
`report_delta`, and the conversion RPC still refuses such items.

---

## 7. `public.convert_subsidy_to_linked` — 8a

### 7.1 Signature

```sql
public.convert_subsidy_to_linked(
  p_id uuid,
  p_expected_status public.subsidy_status,
  p_expected_version integer,
  p_verified_transactions jsonb,
  p_expected_report_delta jsonb,
  p_reason text,
  p_dry_run boolean DEFAULT false
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
```

Owner `postgres`; `REVOKE ALL FROM PUBLIC, anon, service_role`; `GRANT EXECUTE
TO authenticated`. Exactly one overload. Extends the design signature (§8 of
the design) with `p_expected_status` and `p_dry_run`, following PR2/PR6/PR7.

### 7.2 Inputs

`p_verified_transactions` — array of 0..20 entries (empty allowed; more than 20
→ `22023 subsidy_invalid_input`, checked before any lock; PR5 parsers cap at
100, `20261208140000_…:346`), strict objects, unique `transaction_id`:

```json
[{
  "transaction_id": "uuid",
  "expected_version": 4,
  "allocated_amount": 12000,
  "actual_quantity": null,
  "actual_unit_price": null,
  "purchase_note": null
}]
```

- `allocated_amount`: integer yen `1..2147483647`; quantity/unit price/note
  follow PR4 column limits and PR5 parsing (reuse
  `private.subsidy_purchase_parse_allocations` semantics for the link fields).
- Each entry adds exactly one new pair `(p_id, transaction_id)`; existing
  allocations of that transaction to other items are preserved and are not
  supplied.
- `p_expected_report_delta`: `NULL` allowed only in dry-run; required for
  execution. Shape `{"fiscal_year_id": int, "accounting_group_id": uuid,
  "expenses": int, "pending": int, "income": int}` with exactly these keys.
- `p_reason`: required, trimmed nonblank, ≤ 1000 characters (dry-run may pass
  NULL; the result then carries `reason_required: true`).
- Null required scalars, unknown keys, duplicates, non-integer yen and malformed
  types → `22023 subsidy_invalid_input` before any lock (also in dry-run).

### 7.3 Authorization and flag

1. Actor via `private.subsidy_purchase_actor()`: authenticated, active
   non-deleted profile, not password-pending, not Tier 7. That helper raises
   `subsidy_purchase_permission_denied` (not the conversion key) for an
   inactive profile or a Tier 7 actor (`20261208140000_…:170-176`). The reused
   key is mapped in §8 rather than caught and re-raised.
2. 会計 or admin; else `42501 subsidy_conversion_permission_denied`.
3. Flag (Q2 = A): execution requires `private.subsidy_linked_ledger_enabled()`;
   else `42501 subsidy_linked_feature_disabled`. Dry-run ignores the flag and
   reports it as a blocker so the preview remains usable while the flag is off.
4. `can_file_into_group` on the item group (and therefore every attached
   transaction group, which must equal it); else `42501
   subsidy_group_filing_denied`.
5. Visibility: item must be live and readable under the item SELECT policy
   predicate; each transaction must satisfy `private.subsidy_purchase_tx_visible`.
   Missing, deleted or unreadable → `P0002 subsidy_item_not_found` /
   `subsidy_purchase_not_found`, identical in dry-run.
6. Attached transaction FY: 会計 needs a current-FY transaction; admin may
   attach a past-FY one (PR5 §5.7). Else `42501 subsidy_past_year_denied`.

### 7.4 Locking and revalidation

1. Validate inputs and actor without locks.
2. Lock every `transaction_id` in `p_verified_transactions` `FOR UPDATE ORDER BY
   id`.
3. Read their current purchase allocations (unlocked set `L0`) and compute the
   item union `U = {p_id} ∪ items already allocated on those transactions`.
4. Lock `U` `FOR UPDATE ORDER BY id`.
5. In new statements: re-read allocations (`≠ L0` → `55000
   subsidy_conversion_conflict`), item row, transaction rows.
6. Compare `p_expected_status`/`p_expected_version` with the item and each
   `expected_version` with its transaction → `55000 subsidy_conversion_conflict`.
7. Evaluate blockers (§7.5), compute the report delta (§7.6).
8. Dry-run returns here. Execution compares `p_expected_report_delta` with the
   recomputed value → mismatch `55000 subsidy_conversion_preview_stale`; then
   raises the first blocker if any, else mutates (§7.7).

Never acquire a transaction lock after an item lock. Discovery of FK rows,
links and filings for `p_id` happens after the item lock (they cannot be added
for a locked legacy item through any RPC). The body runs in a subtransaction
that translates `deadlock_detected`/`serialization_failure` into `55000
subsidy_conversion_conflict`; normal paths must not depend on it (two-session
tests, §11.2). A `unique_violation` (for example a UUID collision on the
conversion `id` or `operation_id`, or a pre-existing conversion row) is
translated to `55000 subsidy_conversion_conflict` in the same way, as 7a did for
grant create (13a5297). It is not reachable on the normal path.

### 7.5 Preconditions and blockers by item state

Precedence after §7.3/§7.4 checks: already linked → FY → inconsistent state →
stays-legacy statuses (領収書提出済 / 受領済 / 却下 / 申請拒否 →
`status_not_convertible`, even with legacy FK rows, §4.2) → FK rows → other
status rules → transaction rules → reason. Dry-run returns blockers
with `can_execute: false`; execution raises the first blocker's mapped error.

| Item state (live, current FY unless stated) | Attach | Outcome | Blocker key when refused |
|---|---|---|---|
| Already `linked` | — | refused | `subsidy_conversion_already_linked` |
| Not current FY (any role) | — | refused | `subsidy_conversion_not_current_year` |
| `filing_locked`, links or filings on a legacy item | — | refused | `subsidy_conversion_inconsistent_state` |
| Legacy FK transactions exist (any, incl. deleted/rejected), status not 領収書提出済 / 受領済 / 却下 / 申請拒否 | — | refused | `subsidy_conversion_legacy_fk_present` |
| 受付中 / 受付済 / 申請中 | none allowed | convert, delta 0 | `subsidy_conversion_purchase_not_allowed` if any supplied |
| 審査通過, `approved_amount` null/≤ 0 | — | refused | `subsidy_conversion_approved_amount_required` |
| 審査通過, 実経費額 0/null, no item receipt | 0..n | convert; income −算定額 | — |
| 審査通過, 実経費額 0/null, item receipt present (Q5, review N7) | ≥ 1 required | convert; income −算定額 | `subsidy_conversion_purchase_required` |
| 審査通過, 実経費額 > 0 | ≥ 1 required (Q5 = A) | convert; income −算定額, expenses −実経費額 | `subsidy_conversion_purchase_required` |
| 領収書受領済 | — | refused | `subsidy_conversion_move_back_required` |
| 未執行 | ≥ 1 required | convert; expenses −実経費額 (0 if none) | `subsidy_conversion_purchase_required` |
| 領収書提出済 / 受領済 / 却下 / 申請拒否 | — | refused | `subsidy_conversion_status_not_convertible` |
| Soft-deleted | — | not found | `P0002 subsidy_item_not_found` |
| Item has an item-level receipt | allowed (required for 審査通過 with 実経費額 0/null, row above) | receipt kept on the item; warning | — |

Transaction rules (each attached entry; same as `link_existing_subsidy_purchase`
except the item status rule):

| Rule | Key |
|---|---|
| Expense, `amount < 0`, no transfer, no legacy FK, no grant link | `subsidy_purchase_state_invalid` |
| Approval `pending` or confirmed (`subsidy_purchase_is_confirmed`); not rejected/received | `subsidy_purchase_state_invalid` |
| Nonblank receipt | `subsidy_receipt_required` |
| Same group as the item | `subsidy_invalid_input` |
| `refunded` and already has purchase links (PR5 Q1 = A) | `subsidy_transition_consult_required` |
| Existing + new allocation ≤ `abs(amount)` | `subsidy_purchase_allocation_exceeded` |
| Any sibling item already allocated on it is frozen (`subsidy_purchase_assert_items_mutable`) | `subsidy_purchase_locked` / `subsidy_transition_consult_required` |
| Transaction `fiscal_year_id` null or unknown (same as `link_existing_subsidy_purchase`, `20261208140000_…:1365-1371`; checked before the FY rule) | `22023 subsidy_purchase_fiscal_year_invalid` |
| FY rule §7.3 (6) | `subsidy_past_year_denied` |

The 審査通過 → 未執行 exception: PR5 Q2 = A forbids new links to non-審査通過
items for every other RPC. Conversion is the single path that attaches to a
未執行 item, and only to the item being converted, in the same transaction that
makes it linked (STATE line 281). After conversion, PR5/PR6 rules apply
unchanged.

### 7.6 Report delta and preview binding

Computed from the locked item with `private.subsidy_legacy_virtual_contribution`
(§4.1). Shape in results and in `p_expected_report_delta`:

```json
{"fiscal_year_id": 2026, "accounting_group_id": "uuid",
 "expenses": -12000, "pending": 0, "income": -10000, "remaining": -2000}
```

(`remaining` is returned for display and is not part of the input.) Today the
delta depends only on fields covered by the item version, so the binding is
redundant by construction; it is kept because it is what the user saw and
acknowledged, and it protects against a future formula change between preview
and execution. Wallet deltas are always empty; the result states
`"wallet_balances_unchanged": true`.

### 7.7 Effects (execution)

All in one DB transaction, after all locks:

1. One item `UPDATE`: `ledger_mode = 'linked'`, `purchase_revision =
   purchase_revision + 1` only if ≥ 1 transaction is attached, `updated_at =
   now()`. One version bump (PR2 trigger). No other column changes.
2. Insert one purchase link per attached transaction (`created_by` = actor), in
   transaction-id order.
3. Per attached transaction, one `UPDATE … SET subsidy_purchase_revision =
   subsidy_purchase_revision + 1, updated_at = now()` (one version bump; amount,
   date, wallet, receipt, creator and approval untouched).
4. Insert the `subsidy_item_conversions` row (`item_version_after` from
   `RETURNING`).
5. One `db_rpc` audit row (§7.10). Trusted row audits for the item, links and
   transactions fire as usual.
6. Return the result with versions from `RETURNING`.

Never: create/delete transactions, links of another item, grants or filings;
change status, amounts, group, applicant, FY, wallet, receipts or
`filing_locked`; touch any other item's version. Deferred PR4 invariants run at
commit and must pass (they hold by construction).

### 7.8 Idempotency and retries

- At most one conversion per item: item lock + `ledger_mode` check +
  `UNIQUE (subsidy_item_id)`. A `unique_violation` on the conversion row is
  translated to `55000 subsidy_conversion_conflict` (§7.4).
- A retry after an uncertain response carries the old expected version and
  fails `55000 subsidy_conversion_conflict`; the UI then refreshes and shows
  「移行済み」 if the conversion row exists. No duplicate links or audit rows
  are possible, so no request-replay table is needed.
- A fresh call on a converted item returns blocker
  `subsidy_conversion_already_linked`.

### 7.9 Result shape and warnings

```json
{
  "schema_version": 1,
  "operation": "convert_subsidy_to_linked",
  "dry_run": true, "applied": false, "noop": false,
  "operation_id": null, "conversion_id": null,
  "classification": {"class": "convertible", "reason": "approved_with_candidate"},
  "item": {"id": "uuid", "status": "approved", "version": 3,
           "ledger_mode": "legacy_virtual", "projected_ledger_mode": "linked",
           "requested_amount": 12000, "approved_amount": 10000, "actual_amount": 12000,
           "has_item_receipt": true},
  "legacy_virtual": {"virtual_expense": 12000, "virtual_income": 10000},
  "transactions": [{"transaction_id": "uuid", "version": 4, "version_after": null,
                    "approval_status": "approved", "amount": 12000,
                    "existing_allocated_total": 0, "allocated_amount": 12000}],
  "report_delta": {"fiscal_year_id": 2026, "accounting_group_id": "uuid",
                   "expenses": -12000, "pending": 0, "income": -10000, "remaining": -2000},
  "wallet_balances_unchanged": true,
  "warnings": ["conversion_removes_virtual_income", "conversion_resolves_double_count"],
  "blockers": [],
  "can_execute": true,
  "reason_required": true,
  "self_involved": false
}
```

Dry-run: `applied:false`, `operation_id:null`, `version_after:null`; no writes,
no audit, no conversion row. Applied: versions from `RETURNING`.

Warning enum (closed; a later addition bumps `schema_version` — 7b N4 lesson):

| Key | When | Japanese (8b mapping) |
|---|---|---|
| `conversion_removes_virtual_income` | income_delta < 0 | 算定額 ¥{n} は収入から外れます。支援課からの入金を登録・確認した時点で収入に計上されます。 |
| `conversion_removes_virtual_expense` | expenses_delta < 0 | 旧方式の支出行（¥{n}）は出納帳・予算の集計から外れます。 |
| `conversion_resolves_double_count` | virtual expense > 0 and ≥ 1 attached | 紐付ける経費申請との二重計上が解消されます。 |
| `conversion_purchase_differs_from_actual` | sum of new allocations ≠ 実経費額 (> 0) | 紐付ける金額の合計（¥{a}）が実経費額（¥{b}）と異なります。 |
| `conversion_attaches_confirmed_purchase` | any attached approved/refunded | 承認済みの経費申請は承認状態のまま紐付けます。 |
| `conversion_attaches_refunded_purchase` | any attached refunded | 返金済みの経費申請を紐付けます。紐付け後は内訳を変更できません。 |
| `conversion_legacy_receipt_retained` | item has a receipt | 品目に登録済みの領収書は参照用に残ります。今後の領収書は経費申請に登録してください。 |
| `conversion_self_involved` | actor is applicant or creator of an attached 経費申請 | 自分の申請または経費申請が含まれます。 |
| `conversion_irreversible` | always | 移行は取り消せません。 |

Blocker entries: `{code, field, transaction_id}`; `field` ∈ {`reason`,
`verified_transactions`, null}.

### 7.10 Audit

One semantic row: `table_name = 'subsidy_items'`, `record_id = p_id`,
`action = 'UPDATE'`, `source = 'db_rpc'`, `actor_kind = 'user'`,
`operation_id` = conversion row's. `new_data._rpc`: `name`, `reason`,
`classification`, `item_before` (status, version, ledger_mode, amounts),
`item_after` (version, ledger_mode, purchase_revision), `legacy_virtual`,
`report_delta`, `attached` (transaction id, version before/after, approval
status, allocation, existing allocated total), `warnings`, `self_involved`,
`conversion_id`. Any audit failure rolls back everything. App-side best-effort
audit is not used.

---

## 8. Errors

SQL `MESSAGE` is the stable key; Japanese text lives in the 8b mapping. Reused
keys keep their existing messages.

| SQLSTATE | Key | Japanese UI |
|---|---|---|
| `42501` | `subsidy_auth_required` (reuse) | ログインし直してください |
| `42501` | `subsidy_password_change_required` (reuse) | パスワードを変更してから操作してください |
| `42501` | `subsidy_purchase_permission_denied` (reuse; raised by `private.subsidy_purchase_actor()` for an inactive profile or Tier 7 actor) | existing mapping; 8b shows the same text as the row below |
| `42501` | `subsidy_conversion_permission_denied` | 旧方式からの移行を実行する権限がありません |
| `42501` | `subsidy_linked_feature_disabled` (reuse; new text for this screen) | 新しい管理方式が有効になってから移行できます |
| `42501` | `subsidy_group_filing_denied` (reuse) | この会計グループでは操作できません |
| `42501` | `subsidy_past_year_denied` (reuse) | 過去年度の経費申請を紐付けるには管理者権限が必要です |
| `P0002` | `subsidy_item_not_found` (reuse) | 対象の申請が見つかりません。再読み込みしてください |
| `P0002` | `subsidy_purchase_not_found` (reuse) | 対象の経費申請が見つかりません。再読み込みしてください |
| `55000` | `subsidy_conversion_conflict` | 申請または経費申請が更新されています。再読み込みして確認し直してください |
| `55000` | `subsidy_conversion_preview_stale` | 確認した時点から集計への影響が変わりました。もう一度確認してください |
| `42501` | `subsidy_conversion_already_linked` | この申請はすでに新しい管理方式です |
| `42501` | `subsidy_conversion_not_current_year` | 今年度の申請だけ移行できます |
| `42501` | `subsidy_conversion_inconsistent_state` | データの状態を確認できないため移行できません。管理者に連絡してください |
| `42501` | `subsidy_conversion_legacy_fk_present` | 旧方式の取引が紐付いているため移行できません。管理者に連絡してください |
| `42501` | `subsidy_conversion_status_not_convertible` | この状況の申請は移行できません。旧方式のまま完了してください |
| `42501` | `subsidy_conversion_move_back_required` | 領収書受領済の申請は、審査通過に戻してから移行してください |
| `42501` | `subsidy_conversion_approved_amount_required` | 算定額を登録してから移行してください |
| `42501` | `subsidy_conversion_purchase_required` | 購入に対応する経費申請を選んでください。未提出の場合は先に経費申請を登録してください |
| `22023` | `subsidy_conversion_purchase_not_allowed` | 審査通過前の申請には経費申請を紐付けられません |
| `22023` | `subsidy_purchase_fiscal_year_invalid` (reuse; transaction with a null/unknown fiscal year) | existing message |
| `42501` | `subsidy_conversion_immutable` | 移行記録は変更できません |
| `22023` | `subsidy_invalid_input`, `subsidy_reason_required`, `subsidy_receipt_required`, `subsidy_purchase_state_invalid`, `subsidy_purchase_allocation_exceeded` (reuse) | existing messages |
| `42501` | `subsidy_transition_consult_required`, `subsidy_purchase_locked` (reuse) | existing messages |

Deferred invariant violations stay `23514` and surface as a generic failure;
the RPC validates every expected case before writing.

---

## 9. Interaction with existing RPCs and guards

| Component | Interaction | Required check |
|---|---|---|
| `set_subsidy_status` (PR2/PR6/PR7) | Legacy branch re-checks mode under lock → `55000` if converted meanwhile. After conversion the linked classifier applies: O6 (any link → no return to 受付中), evidence rules, reopen 未執行 → 審査通過 (warn). Legacy status history stays in audit. | pgTAP + race test. |
| `record_subsidy_purchase` / `link_existing_subsidy_purchase` (PR5) | Work on converted 審査通過 items (flag on). `link_existing` is the alternative to attaching at conversion. Neither attaches to 未執行. | pgTAP: record + link after conversion. |
| `decide_linked_purchase` (PR5) | The only way to approve/reject/reimburse an attached pending 経費申請 (ordinary approve action refuses linked purchases). Approve/refund on a converted 未執行 item works; receipt confirmation does not (PR6 §4.7). | pgTAP: approve → refund on converted U item. |
| `update_/delete_linked_purchase` (PR5), `correct_linked_purchase_allocation` (PR6) | Fix a wrong attachment: 審査通過 item — normal PR5 edit; 未執行 item — reopen to 審査通過 (warn), fix, move back to 未執行; refunded attachment — PR6 admin correction (removal) under its rules. | pgTAP: correction removal on a converted U item. |
| Filing (PR6) | Legacy items are never filed-locked; converted items reach 領収書提出済 only through the linked path, so their snapshot contains only real purchases. | none new |
| Grants (PR7) | Only for linked, filed items; legacy 提出済/受領済 are never converted, so no legacy item ever gets a grant (I6). | pgTAP: grant on converted item after V→C→S. |
| PR4 S3/S6, T1, I1–I6 | S3 lets the owner-run RPC flip the mode; S6 blocks linked → legacy once links exist; FK precondition keeps T1/I5 consistent. | pgTAP. |
| PR5c / 7c transaction guards | Apply to attached 経費申請 after conversion: direct edits refused, owner uses purchase RPCs. | pgTAP; manual note for members. |
| PR6c content guard and soft-delete guard | Apply after conversion; a converted 未執行 item with an active attachment cannot be soft-deleted. | pgTAP. |
| `get_budget_usage`, `synthesizeLedgerRows` | No change; mode-driven. Before/after difference must equal the report delta. | pgTAP + Vitest parity. |
| `delete_group_year_data` | Refuses only group-years whose *transactions* carry links (`20261208100000_…:885-891`) and never deletes `subsidy_items`. A converted item with attached 経費申請 therefore blocks the bulk delete of its group-year; a converted item without attachments does not. | documented |
| Applicant hard delete of an own 受付中 item (`actions.ts:366-376`, delete-own-pending policy) | A converted 受付中 item (no links, no filings) is still deletable by its applicant. The conversion row has no FK (§5.2), so the delete succeeds and the conversion record and its audit row remain (review S1). | pgTAP + E2E |
| Receipt retention | No new paths; item receipt and transaction receipts stay referenced. | none new |
| FK race | A Data API INSERT **or UPDATE** of `transactions.subsidy_item_id` (T1 fires on both, `20261208100000_…:443-451`) racing a conversion could pass T1 before the conversion commits; the item `FOR UPDATE` lock does not close it because T1 runs before the RI check. No app path writes that column; residual risk only, detected by §12.5 query V6. | post-check |

---

## 10. Application — 8b

### 10.1 Files

| File / area | Change |
|---|---|
| New `lib/subsidy-conversion.ts` | Strict Zod input/result schemas (`schema_version` 1), warning/blocker/error maps in Japanese, class/reason labels, delta formatting. |
| New `lib/subsidy-conversion-data.ts` | Calls `get_subsidy_conversion_inventory` with the user client; fail closed on error (never shows an empty list as "nothing to do"). |
| New `app/(authenticated)/subsidies/conversion-actions.ts` | `previewSubsidyConversion` (dry-run) and `executeSubsidyConversion`; caller-authenticated; no service role; revalidate `/subsidies`, `/subsidies/manage`, `/subsidies/manage/conversion`, `/applications`, `/ledger`, `/budget`, `/` after an applied run only. |
| New `app/(authenticated)/subsidies/manage/conversion/page.tsx` + client | 「旧方式からの移行」 for 会計/admin (not Tier 7). Lists items grouped by class with reason text and next action; shows the flag state. The summary carries the note 「削除済みは管理者のみ表示」 (soft-deleted items are counted for admin only, §6). |
| New `components/subsidy/conversion-preview-dialog.tsx` | §10.2. |
| `manage/_components/manage-edit-dialog.tsx`, `manage/client-page.tsx` | Linked items: hide 実経費額, 受領日, item 領収書; 算定額 read-only (changed only through the status dialog on entry into 審査通過); note 「新しい管理方式では、購入額は紐付けた経費申請から集計されます」. Stop sending those fields for linked items. |
| Manage list (desktop/mobile) | Badge 「移行済み」 for items with a conversion row; link to the conversion screen for 会計/admin. |
| `lib/audit-log-display.ts` | `convert_subsidy_to_linked` → 「旧方式からの移行」; render report delta, attached 経費申請, reason. |
| `lib/database.types.ts` | Regenerate with `npx -y supabase@2.120.0 gen types typescript --local`. |
| Nits (Q6) | §14. |

### 10.2 Preview dialog

1. Item summary: 申請者, 会計グループ, 状況, 申請額, 算定額, 実経費額 (旧方式).
2. 「移行で集計から外れる旧方式の行」: `[支援金支出] 品名 −¥X`, `[支援金収入] 品名 ¥Y`, or `[未執行] 品名 −¥X`.
3. 「紐付ける経費申請」: candidates from the inventory (date, amount, 状況,
   description, remaining capacity), plus search within the item's group;
   allocation amount input per selection. No prefill from a formula; 実経費額 is
   shown as a hint only. Hidden for 受付中/受付済/申請中. Required for 未執行, for
   審査通過 with 実経費額 > 0, and for 審査通過 with an item receipt and 実経費額 0/null.
4. 「集計への影響（{年度} {グループ}）」: 支出 Δ, 申請中 Δ, 収入 Δ, 残額 Δ;
   「財布の残高は変わりません」.
5. Warnings and blockers in Japanese.
6. 理由 (prefilled 「今年度の申請を新しい管理方式へ移行」, editable).
7. Checkbox 「内容を確認しました。移行は取り消せません」.
8. 「移行する」 enabled only with a fresh executable dry-run, the checkbox, a
   reason and the flag on; otherwise 「新しい管理方式が有効になってから移行できます」.

Preview discipline (PR7 §8.3): any change to selection, allocations, reason or
item/transaction versions invalidates the preview; no auto-retry on `55000`;
refresh and require review; double-submit guard; dry-runs never revalidate.

### 10.3 Linked-item readiness fixes (required before 8c)

- Manager edit dialog as in §10.1 (S4 would otherwise reject 実経費額/領収書
  edits with an unmapped error).
- Map `subsidy_items: linked item must be changed through its RPC` to
  「新しい管理方式の申請は、この項目を直接変更できません」 as a fallback.
- Confirm `/subsidies` shows 「購入を記録」 on linked 審査通過 rows and no item
  receipt upload; `/applications` shows the 内訳 section; ledger badges
  「支援金: {品名}」 / 「支援金対象外（未執行）」 render for converted items
  (E2E §11.4).

### 10.4 Manuals (Japanese)

Update `docs/manual/business-flows/flows.md`, `by-screen.md`, `by-role.md`,
`docs/manual/project-status/features.md`, and add
`docs/manual/subsidy-migration/flag-on-runbook.md` with §13 (checklist, flip SQL,
rollback SQL, verification queries) for the user. Explain: what conversion
changes (予算残 drops by 算定額 until payment is confirmed; 未執行 double count
ends), what it never changes (wallets, past years; a wallet movement appears only
when an attached 経費申請 is later reimbursed), the shared-receipt order (Q3),
convert immediately after the member files a 経費申請 for a 審査通過 item (Q5
double-count window), how members' 経費申請 become linked purchases, and that 受領済/提出済
items finish in the old way.

---

## 11. Test plan

### 11.1 pgTAP (8a)

New files only: `supabase/tests/database/subsidy_conversion_rpc.test.sql`,
`subsidy_conversion_inventory.test.sql`. No existing test file is edited in 8a.

Catalog:

1. Exact signatures, single overload, owner `postgres`, `prosecdef` (RPC) /
   invoker (inventory), `proconfig = {search_path=""}`, EXECUTE only for
   `authenticated`; private helpers not executable by API roles except the two
   IMMUTABLE helpers.
2. Conversion table: columns/checks (including the `classification` set and the
   `jsonb_typeof = 'object'` checks, a rejected insert of each violation), no FK on
   `subsidy_item_id`, ACL (`authenticated=r`, nothing else), RLS on, policies,
   immutability trigger (UPDATE/DELETE) and the BEFORE TRUNCATE trigger for
   postgres/service_role/authenticated.
3. Function-body assertions use `md5(replace(prosrc, E'\r', ''))`.
4. Existing functions untouched: hashes of `set_subsidy_status`,
   `get_budget_usage`, PR5/PR7 RPCs unchanged.

Behaviour:

5. Auth matrix: 会計, admin allowed; applicant, Tier 7 (with and without a
   privileged role), password-pending, inactive profile, anon, service_role
   denied. The expected key is pinned per row: authenticated claim without uid →
   `subsidy_auth_required`; password-pending → `subsidy_password_change_required`;
   inactive profile and Tier 7 → `subsidy_purchase_permission_denied` (raised by
   `private.subsidy_purchase_actor()`); active applicant →
   `subsidy_conversion_permission_denied`; anon and service_role → native
   permission denied for function (no EXECUTE).
6. Flag: dry-run works with flag false (blocker present, numbers correct);
   execution flag false → `subsidy_linked_feature_disabled`; flag true → applied.
7. Every row of §7.5 (status × attach count), incl. 領収書受領済 →
   `move_back_required`, 未執行 without attachment, 審査通過 actual > 0 without
   attachment, 審査通過 with item receipt and 実経費額 0/null without attachment
   (`receipt_without_actual`: dry-run class and `purchase_required` at execution;
   with attachment: converts as `approved_no_purchase`), 算定額 missing, past FY
   for admin and 会計, soft-deleted →
   `P0002`, already linked, legacy filing_locked/link/filing fixtures, FK rows
   (live, deleted, rejected), and a 受領済 item with one FK transaction
   classified `not_convertible:paid_stays_legacy` (not `legacy_fk_transactions`).
8. Every transaction rule of §7.5 incl. refunded first attachment allowed,
   refunded with existing links refused, allocation cap with existing siblings,
   sibling item frozen, group mismatch, no receipt, income, transfer, rejected,
   deleted, unreadable (RLS-equivalent), past-FY transaction for 会計,
   transaction with null/unknown `fiscal_year_id` → `22023
   subsidy_purchase_fiscal_year_invalid`.
9. Input grammar: unknown keys, duplicates, decimals/strings/overflow, null
   required fields, `p_expected_report_delta` missing in execution, extra keys,
   `p_verified_transactions` with 0, 20 (accepted at the grammar level) and 21
   entries (`22023 subsidy_invalid_input` before any lock).
10. Effects: item JSON before/after differs only in `ledger_mode`,
    `purchase_revision` (iff attached), `version` (+1), `updated_at`; each
    attached transaction differs only in `subsidy_purchase_revision`, `version`
    (+1), `updated_at`; sibling items' versions unchanged; links created with
    actor; conversion row and one `db_rpc` row share `operation_id`.
11. Report delta: as 会計, `get_budget_usage(current FY)` before minus after
    equals the returned delta for the item's group, and is unchanged for every
    other group and for FY2025 fixtures; per-wallet sums over `transactions`
    unchanged.
12. Preview binding: wrong `p_expected_report_delta` → `55000
    subsidy_conversion_preview_stale`, nothing written.
13. Dry-run, blocked and conflict paths write nothing (row counts of items,
    links, transactions, audit, conversions unchanged).
14. Forced audit failure rolls back the mode flip, links, revisions and
    conversion row.
15. Repeat after success: stale version → `55000`; fresh version →
    `already_linked`. A pre-inserted conversion row for a still-legacy item (as
    `postgres` in the test) makes the call fail with `55000
    subsidy_conversion_conflict`, not a raw `23505` (`unique_violation`
    translation).
16. After conversion: linked lifecycle works end to end (V: record purchase →
    decide approve + receipt confirm → filing → grant create/confirm → paid;
    U: decide approve → refund of the attached 経費申請; reopen U → V); linked
    → legacy refused by S6 once links exist.
17. Inventory (the RPC is `SECURITY INVOKER`; soft-deleted rows are visible to
    admin only under RLS, §6): fixture set covering every §4.2 reason, including
    soft-deleted items and `receipt_without_actual`.
    (a) As admin, the RPC returns the same class/reason per item as the literal
    §4.3 query (copied into the test, run as `postgres`).
    (b) As 会計, the RPC returns the §4.3 result minus the soft-deleted rows
    (no `soft_deleted` entries in `items` or `summary`).
    (c) RLS: a 会計 without read access to a group does not receive its
    candidates.
    (d) `possible_double_count` is true exactly for live legacy 領収書提出済 /
    受領済 items with a candidate, equals the §4.3 column, and leaves class,
    reason and `report_delta` unchanged.
18. Applicant hard-deletes own converted 受付中 item (review S1): a legacy 受付中
    item is converted by 会計; the applicant then deletes it through the
    delete-own-pending policy → exactly 1 row deleted, and the
    `subsidy_item_conversions` row and its `db_rpc` audit row are still present
    (`subsidy_item_id` resolves to no item).

### 11.2 Two-session concurrency

`scripts/test-subsidy-conversion-concurrency.sh` (LF, pattern of
`scripts/test-subsidy-grant-concurrency.sh`): local-URL guard, `ON_ERROR_STOP`,
barriers while the winner is open, bounded `lock_timeout`/`statement_timeout`,
flag restored to `'false'` on exit, no `.env*` reads, fail on any class-40
SQLSTATE.

| Race | Required outcome |
|---|---|
| convert × convert, same item | one applied; other `55000`; one conversion row, one audit row |
| convert × `set_subsidy_status` (legacy path), same item | serialised; status-first → convert `55000`; convert-first → status `55000`; never a legacy-classified change on a linked item |
| convert × manager Data API edit of 実経費額/算定額 | edit-first → convert `55000`; convert-first → edit refused by S4 |
| convert × `soft_delete_subsidy_item` | delete-first → convert `P0002`; convert-first → delete succeeds only if no active link, else `subsidy_item_linked_delete_locked` |
| convert (attach T) × ordinary edit/approve/delete of T through the Data API | serialised on T; T-first → convert `55000`; convert-first → direct write refused by PR5c |
| convert (attach T) × `link_existing_subsidy_purchase` on T for another item | serialised on T; loser `55000`; fresh retry succeeds if capacity remains |
| two conversions attaching the same T to different items | serialised on T; second `55000`; retry with fresh version succeeds (T not refunded) |
| convert (attach T, already linked) × `decide_linked_purchase` refund of T | refund-first → retry refused `subsidy_transition_consult_required` |
| convert × `get_budget_usage` | reader sees all-before or all-after |

Also re-run the existing status, purchase, lifecycle and grant scripts.

### 11.3 Vitest (8b)

- Schemas/decoders: strict result, unknown `schema_version`, unknown warning,
  malformed delta, non-safe integers.
- Delta display and sign conventions; 残額 = 収入Δ − 支出Δ − 申請中Δ.
- Preview invalidation on every input; execute disabled without fresh
  executable preview, checkbox, reason or flag.
- Status-specific attachment UI (hidden for 受付中/受付済/申請中; required for
  未執行 and for 審査通過 with 実経費額 > 0).
- `55000` refresh without auto-retry; double-submit guard.
- Inventory read failure renders an error, never an empty list.
- The summary shows 「削除済みは管理者のみ表示」; `receipt_without_actual` label and
  next action render; the attachment is required for it.
- `synthesizeLedgerRows` parity: rows before minus rows after a conversion equal
  the virtual rows listed in the preview.
- Manager edit dialog hides legacy fields for linked items; legacy items
  unchanged.
- Audit display label and payload rendering; absorbed nit tests (§14).

### 11.4 E2E (8b), local Supabase only

`e2e/subsidy-conversion.spec.ts` (local flag set true in setup, restored after):

1. 会計 converts a legacy 審査通過 item without attachment; ledger virtual rows
   disappear; 予算残 changes by the previewed delta; applicant then sees
   「購入を記録」.
2. 未執行 item + member's pending 経費申請: convert with attachment; ledger shows
   one row with 「支援金対象外（未執行）」; 会計 approves and reimburses through
   the purchase dialog.
3. 審査通過 with 実経費額 > 0: blocked without attachment, succeeds with it;
   double count resolved. Same for 審査通過 with an item receipt and 実経費額
   0/null (`receipt_without_actual`).
4. 受領済 / 領収書提出済 / 却下 listed as not convertible with reasons.
5. Flag false: preview visible, 「移行する」 disabled with the message.
6. Stale preview after a concurrent edit → refresh prompt.
7. Applicant and Tier 7 cannot open the screen.
8. Linked item edit dialog hides legacy fields.
9. Mobile layout of the screen and dialog.
10. Applicant hard-deletes their own converted 受付中 item from `/subsidies`
    (review S1): the delete succeeds, the item disappears from the applicant's
    list, and the conversion record remains (verified through the local database
    helper the other subsidy specs use).
11. Existing subsidy specs (status, purchase, lifecycle, grant) still pass.

### 11.5 Commands

```bash
npm run lint
npm run typecheck
npx vitest run
npx supabase db reset --local
npx supabase db lint --local
npx supabase test db --local
bash scripts/test-subsidy-status-concurrency.sh
bash scripts/test-subsidy-purchase-concurrency.sh
bash scripts/test-subsidy-lifecycle-concurrency.sh
bash scripts/test-subsidy-grant-concurrency.sh
bash scripts/test-subsidy-conversion-concurrency.sh
npx -y supabase@2.120.0 gen types typescript --local
npm run build
E2E_PORT=3100 npm run e2e
```

Run `db reset` before pgTAP (concurrency scripts leave linked data). Build/E2E
use `npx supabase status -o env` values, never `.env.local`.

---

## 12. Release plan

### 12.1 Stages and compatibility

| Stage | Ships | Compatible with | Touches prod data? |
|---|---|---|---|
| **8a DB** | Migration §5, new pgTAP files, concurrency script, types, 7c N2 `COMMENT ON FUNCTION` (no existing test file touched) | Deployed PR7 app (new objects unused; no existing body changed) | No. Schema only; asserts flag `'false'`. |
| **8b App** | Conversion screen/dialog, linked edit-dialog fixes, audit labels, manuals, 7b N3/N5/N7, 7c N3 | 8a DB. Unsupported on pre-8a DB (prevent by order). Flag false: preview only. | No. |
| **8c Flag-on (operational)** | Readiness checklist (§13), user flips the flag, 会計 converts items in the UI | 8a + 8b live | **Yes**: the flip (user SQL) and each conversion (human-run RPC). |

No 8c migration is planned. A defect found during 8c is fixed forward with a new
PR; no migration written after the flip may assert the flag is `'false'`.

Rollback: 8b → revert app to the PR7 build; converted items stay linked and are
maintained by PR5–7 UI. 8a is not rolled back once a conversion exists (forward
fixes). Flag → `'false'` stops new linked items, purchase creation, grant
creation and conversions; maintenance of existing linked items continues.

### 12.2 Sequence

1. User decides Q1–Q7; record them at the top of this spec.
2. User runs §4.3 (1)–(3) in prod (read-only) and shares counts; resolve every
   `needs_manual_action` row that will be converted. Query (2) was already run on
   2026-12-09 (see "Prod inventory"); re-run all three with the N7/N8 revisions
   of §4.3 before 8c.
3. 8a: PR → develop (CI incl. e2e) → staging deploy check (§12.3) → release to
   main → **Production DB approval (user)** → §12.3 on prod.
4. 8b: PR → develop → main → Vercel Production → §12.4.
5. 8c: §13.

### 12.3 After 8a (staging, then prod; read-only)

```sql
SELECT version FROM supabase_migrations.schema_migrations
ORDER BY version DESC LIMIT 5;                      -- expect 20261209100000 first

SELECT p.oid::regprocedure, pg_catalog.pg_get_userbyid(p.proowner) AS owner,
       p.prosecdef, p.proconfig, p.proacl
FROM pg_catalog.pg_proc AS p
JOIN pg_catalog.pg_namespace AS n ON n.oid = p.pronamespace
WHERE n.nspname = 'public'
  AND p.proname IN ('convert_subsidy_to_linked', 'get_subsidy_conversion_inventory')
ORDER BY 1;                 -- convert: definer, search_path="", authenticated only; inventory: invoker

SELECT grantee, privilege_type FROM information_schema.role_table_grants
WHERE table_schema = 'public' AND table_name = 'subsidy_item_conversions'
ORDER BY 1, 2;                                      -- authenticated SELECT only

SELECT relrowsecurity FROM pg_catalog.pg_class
WHERE oid = 'public.subsidy_item_conversions'::regclass;          -- true

SELECT count(*) AS conversions FROM public.subsidy_item_conversions; -- 0
```

Plus the PR7 baseline set (PR7 spec §11.2): flag exactly `'false'`, 0 links,
0 linked items, 0 filings, tx/item distributions unchanged apart from ordinary
user activity (end of PR7: tx 303, items 109 incl. 8 soft-deleted).

### 12.4 After 8b

Vercel Production success and sha recorded; flag still `'false'`; 会計 opens
「旧方式からの移行」, sees the inventory and a dry-run preview, and the execute
button is disabled. No production writes, including rolled-back probes.

### 12.5 After the flip and after each conversion session (8c, read-only)

```sql
-- V1 flag and its flip record
SELECT key, value FROM public.system_config WHERE key = 'subsidy_linked_ledger_enabled';
SELECT changed_at, actor_kind, old_data ->> 'value' AS old_value, new_data ->> 'value' AS new_value
FROM public.audit_logs
WHERE table_name = 'system_config' AND record_id = 'subsidy_linked_ledger_enabled'
ORDER BY changed_at DESC LIMIT 3;

-- V2 conversions vs item state (LEFT JOIN: the conversion row has no FK and
--    outlives a hard-deleted item, so si.* is NULL for such a row)
SELECT c.converted_at, c.subsidy_item_id, si.name, si.status, si.ledger_mode,
       c.classification, c.report_delta,
       jsonb_array_length(c.attached_transactions) AS attached
FROM public.subsidy_item_conversions AS c
LEFT JOIN public.subsidy_items AS si ON si.id = c.subsidy_item_id
ORDER BY c.converted_at;   -- every row with an item: ledger_mode = 'linked'; item NULL = hard-deleted

-- V3 recorded delta equals the legacy contribution of item_before (expect 0 rows)
SELECT c.id
FROM public.subsidy_item_conversions AS c
CROSS JOIN LATERAL (
  SELECT c.item_before ->> 'status' AS status,
         COALESCE((c.item_before ->> 'actual_amount')::bigint, 0) AS actual,
         COALESCE((c.item_before ->> 'approved_amount')::bigint, 0) AS approved
) AS b
WHERE (c.report_delta ->> 'expenses')::bigint <>
        CASE WHEN b.status IN ('approved','receipt_received','receipt_submitted','paid','unexecuted')
              AND b.actual > 0 THEN -b.actual ELSE 0 END
   OR (c.report_delta ->> 'income')::bigint <>
        CASE WHEN b.status IN ('approved','receipt_received','receipt_submitted','paid')
              AND b.approved > 0 THEN -b.approved ELSE 0 END
   OR (c.report_delta ->> 'pending')::bigint <> 0;

-- V4 linked items created before the flip must all have a conversion (expect 0 rows)
SELECT si.id, si.created_at
FROM public.subsidy_items AS si
WHERE si.ledger_mode = 'linked'
  AND NOT EXISTS (SELECT 1 FROM public.subsidy_item_conversions AS c WHERE c.subsidy_item_id = si.id)
  AND si.created_at < '<flip changed_at from V1>';

-- V5 link invariants (expect 0 rows each)
SELECT t.id FROM public.subsidy_item_links AS l
JOIN public.transactions AS t ON t.id = l.transaction_id
WHERE l.role = 'purchase'
GROUP BY t.id, t.amount
HAVING sum(l.allocated_amount)::bigint > pg_catalog.abs(t.amount::bigint);

SELECT l.id FROM public.subsidy_item_links AS l
JOIN public.subsidy_items AS si ON si.id = l.subsidy_item_id
JOIN public.transactions AS t ON t.id = l.transaction_id
WHERE si.ledger_mode <> 'linked'
   OR si.accounting_group_id IS DISTINCT FROM t.accounting_group_id
   OR t.subsidy_item_id IS NOT NULL;

-- V6 no legacy FK points at a linked item (expect 0 rows)
SELECT t.id FROM public.transactions AS t
JOIN public.subsidy_items AS si ON si.id = t.subsidy_item_id
WHERE si.ledger_mode = 'linked';

-- V7 past fiscal years untouched (expect only legacy_virtual)
SELECT si.fiscal_year_id, si.ledger_mode, count(*)
FROM public.subsidy_items AS si
JOIN public.fiscal_years AS fy ON fy.year = si.fiscal_year_id
WHERE fy.is_current IS NOT TRUE
GROUP BY 1, 2 ORDER BY 1, 2;

-- V8 current-FY legacy virtual totals per group (capture before conversions, compare after:
--     before - after = -(sum of report_delta) per group, plus explained ordinary activity)
SELECT ag.name AS group_name,
  sum(CASE WHEN COALESCE(si.actual_amount, 0) > 0 THEN si.actual_amount ELSE 0 END) AS virtual_expenses,
  sum(CASE WHEN si.status <> 'unexecuted' AND COALESCE(si.approved_amount, 0) > 0
           THEN si.approved_amount ELSE 0 END) AS virtual_income,
  count(*) AS legacy_items
FROM public.subsidy_items AS si
JOIN public.fiscal_years AS fy ON fy.year = si.fiscal_year_id AND fy.is_current IS TRUE
LEFT JOIN public.accounting_groups AS ag ON ag.id = si.accounting_group_id
WHERE si.deleted_at IS NULL AND si.ledger_mode = 'legacy_virtual'
  AND si.status IN ('approved','receipt_received','receipt_submitted','paid','unexecuted')
GROUP BY ag.name ORDER BY ag.name;

-- V9 conversion audit pairing (expect equal counts)
SELECT (SELECT count(*) FROM public.subsidy_item_conversions) AS conversions,
       (SELECT count(*) FROM public.audit_logs
         WHERE source = 'db_rpc' AND table_name = 'subsidy_items'
           AND new_data -> '_rpc' ->> 'name' = 'convert_subsidy_to_linked') AS audit_rows;
```

Plus the 未執行 re-run of §4.3 (1): converted rows now `already_linked`.

---

## 13. Flag-on readiness checklist and runbook (8c)

Every item has an owner and evidence. The flip happens only when all are done.

| # | Check | Owner | Evidence |
|---|---|---|---|
| R1 | PR2, PR4–PR7 and 8a released; prod last migration `20261209100000`; 8b on Vercel Production | main agent | §12.3, §12.4 outputs |
| R2 | Prod baseline right before the flip: flag `'false'`, 0 links, 0 linked items, 0 filings, 0 conversions | user runs, main verifies | query output |
| R3 | Inventory run and reviewed; each `needs_manual_action` row has a decision (act or leave legacy) | user + 会計 | §4.3 output |
| R4 | Exactly one active `financial_accounts` row of type `bank` exists (the grant dialog pre-selects a wallet only in that case, `lib/subsidy-grant.ts:364-372`), or 会計 is told to select the wallet manually | user runs | `SELECT id, name, is_active FROM public.financial_accounts WHERE type = 'bank' AND is_active;` |
| R5 | §10.3 fixes verified in production UI (flag off) | main agent | screenshots / E2E |
| R6 | CI green incl. all subsidy E2E specs with local flag on | CI | run link |
| R7 | Manuals and member announcement ready (「購入を記録」, 予算残 change, 未執行 reimbursement procedure) | user | docs/manual diff, announcement draft |
| R8 | Q7 = A: staging rehearsal done (flip, convert 2–3 items, §12.5, flip back or keep) | user | staging outputs |
| R9 | Rollback SQL reviewed (below) | user | — |
| R10 | Open nits closed or deferred per Q6 | main agent | §14 |
| R11 | PR6 follow-ups F1/T1/N1/N5/N6/N8 and 6a S1/S2 closed in 6c (per `.claude/STATE.md`) | main agent | STATE line 274 |

Runbook:

1. **8c-1 Flip (user, prod SQL Editor):**

   ```sql
   BEGIN;
   SELECT key, value FROM public.system_config
   WHERE key = 'subsidy_linked_ledger_enabled' FOR UPDATE;   -- expect 'false'
   UPDATE public.system_config SET value = 'true'
   WHERE key = 'subsidy_linked_ledger_enabled' AND value = 'false';  -- expect UPDATE 1
   COMMIT;
   ```

2. **8c-2 Verify** V1; open `/subsidies` as a member and `/subsidies/manage`
   as 会計 (no errors; legacy items unchanged).
3. **8c-3 Capture** V8 (before conversions).
4. **8c-4 Convert (会計, UI)**: one item at a time, preview → confirm. Order: 受付中/受付済/申請中
   → 審査通過 → 未執行 with filed reimbursements (all items of a shared receipt
   before that receipt is reimbursed, Q3 = A). Convert a 審査通過 item
   immediately after its member files the 経費申請 (Q5 double-count window).

   **Shared receipt (one 経費申請 covering several items).** Attach the same
   経費申請 to every item it covers, each conversion with that item's own
   allocation (the part of the receipt that belongs to the item). Never put the
   full receipt amount on the first item: the RPC requires existing + new
   allocations ≤ |amount| (`subsidy_purchase_allocation_exceeded`, §7.5), so a
   full first allocation leaves no capacity for the other items. Do not rely on
   the name-match candidate list (§4.1, §6) to find the receipt: it is a hint
   only and misses a shared receipt whose amount differs from each item's
   実経費額 and whose description does not contain the item name. The RPC does
   not restrict attachments to candidates; it accepts any 経費申請 the caller
   can read (§7.3 (5)) that passes the §7.5 transaction rules — live expense
   with `amount < 0`, no transfer, no legacy FK, no grant link, approval
   pending or confirmed, nonblank receipt, same accounting group as the item,
   enough unallocated capacity, not refunded-and-already-linked, siblings not
   frozen, and a current-FY transaction for 会計 (admin may attach a past-FY
   one). 会計 may therefore pick a transaction that is not in the candidate
   list; the 8b dialog offers a search within the item's group (§10.2).
5. **8c-5 Verify** V2–V9 after each session; investigate any difference.
6. **8c-6 Close #90** after 8c-5 passes (auto-close policy).

Rollback (user): `UPDATE public.system_config SET value = 'false' WHERE key =
'subsidy_linked_ledger_enabled';` Converted items stay linked; maintenance
continues; conversions stop.

---

## 14. Open nits disposition (Q6 = A)

| Nit | Stage | Change |
|---|---|---|
| 7b N3 stale overpayment ack → generic error | 8b | In `grant-confirm-dialog`, treat `subsidy_invalid_input` with `overpayment_confirmed: true` as 「確認内容が変わりました。確認し直してください」; reset acknowledgement and drop the preview. Vitest. |
| 7b N5 orphaned evidence after a definite create failure | 8b | Call `discardReceiptUpload(path)` on definite failure, file change, or close without success (never on uncertain). Vitest. |
| 7b N7 grant candidates not filtered by `can_file_into_group` | 8b | Filter candidates with the same predicate the purchase candidate reader uses. Vitest. |
| 7c N2 duplicate helper | 8a | `COMMENT ON FUNCTION private.transaction_has_any_grant_link(uuid)` explaining why the 7a helper's ACL stays closed. Comment only; no body change and no test file touched. |
| 7c N3 purchase-specific lookup-failure text | 8b | 「紐付け情報の取得に失敗しました。再読み込みしてください」 in `app/actions.ts`; update the pinned test. |
| 7b N4 strict top-level decoder | — | No change; PR8 results follow the same rule and bump `schema_version` on any shape change. |

Not in PR8: 7c N1 (migration comment) and 7c N4 (catalog test) were fixed in
commit `81be1d5`. The migration comment already reads "caller-settable
bookkeeping, not business data"
(`supabase/migrations/20261208190000_subsidy_pr7_grant_write_guards.sql:10-15`)
and the test checks the real `pg_trigger` list and pins the message
(`supabase/tests/database/subsidy_grant_write_guards.test.sql:214-224`,
`:524-531`). `.claude/STATE.md:286` lists the open nits as 7b N3/N5/N7 and
7c N2/N3 only. 8a therefore changes no existing test file.

### Review disposition (`.claude/docs/reviews/pr8-spec-review.md`)

| Finding | Disposition |
|---|---|
| S1 conversion FK | Applied: no FK on `subsidy_item_id` (§5.2), V2 LEFT JOIN (§12.5), pgTAP 18 (§11.1), E2E 10 (§11.4), §9 row, Q1 note. |
| S2 reopened 7c N1/N4 | Applied: removed from §1 Q6, §5.1, §11.1, §12.1, §14. |
| S3 inventory RLS | Applied: §6 note, §10.1 label, test 17 split into (a) admin, (b) 会計, (c) RLS candidates. |
| N1 permission key | Applied: map `subsidy_purchase_permission_denied` in §8 (no catch/re-raise); keys pinned in §11.1 (5). |
| N2 transaction FY null | Applied: §7.5 rule, §8 key, §11.1 (8). |
| N3 length cap | Applied: 0..20 entries, §7.2, §11.1 (9). |
| N4 `unique_violation` | Applied: translated to `55000` (§7.4, §7.8), §11.1 (15). |
| N5 post-condition block | Applied with one change: before/after comparison of the item mode distribution instead of an absolute "0 linked items", so a staging database that already holds linked items still deploys. Flag re-assert and 0 conversions as in the review. |
| N6 truncate/CHECKs | Applied: BEFORE TRUNCATE trigger; `classification` restricted to the four convertible reasons; `jsonb_typeof = 'object'` on `legacy_virtual` / `report_delta`. |
| N7 receipt without actual | Applied: new class `receipt_without_actual` (§4.2, §4.3, §5.3, §7.5, §10.2), Q5 text. |
| N8 inventory output | Applied: zeroed deltas outside convertible/needs_manual_action by limiting the status lists; `status` added to the GROUP BY of (2); expected-picture note. Alternative of renaming the columns not taken. |
| N9 `delete_group_year_data` | Applied: §9 row corrected. |
| N10 R4 wallet | Applied: exactly one active bank wallet, or manual selection. |
| N11 Q1 framing | Applied: three notes under Q1. |
| N12 Q5 framing | Applied: double-count window and wallet effect under Q5; runbook order in 8c-4 and manuals. |
| N13 FK race | Applied: §9 row covers Data API UPDATE and why the item lock does not close it. |

---

## 15. Risks and mitigations

| Risk | Impact | Mitigation |
|---|---|---|
| 予算残 drops by 算定額 for converted 審査通過 items | Groups think budget was lost | Preview shows the exact delta; manual and announcement explain; income returns when the grant is confirmed (PR7). |
| Wrong 経費申請 attached | Purchase counted under the wrong item | Candidate hints + human selection + preview; fixes through PR5/PR6 paths (§9); audit + conversion row keep the original. |
| Shared receipt reimbursed before all its items are converted | Later conversions blocked (consult) | Q3 procedure in the manual; Q3 = B if it becomes common. |
| Preview and execution diverge | Unreviewed numbers applied | Exact item/transaction versions + bound report delta → `55000`. |
| Legacy and linked rules coexist in FY2026 | Confusing totals | Q1 = A minimises the mix; paid/submitted legacy items are finished business. |
| Manager edit dialog sends legacy fields for linked items | Raw S4 error, blocked edits | §10.3 fix is a readiness gate (R5). |
| A post-flip migration copies the "flag must be false" assertion | Prod deploy fails | Called out in §12.1; reviewers check new migrations. |
| FK insert racing a conversion | FK row pointing at a linked item | No app writer; V6 detects; the row is then an ordinary counted transaction (no double count). |
| Flag rolled back after conversions | New items legacy again while converted stay linked | Supported dual mode; maintenance unaffected; documented. |
| Fiscal-year rollover during the conversion window | Items become past FY mid-session | FY checked under lock; conversion is planned for December, rollover is April. |
| Inventory RPC misses rows hidden by RLS (soft-deleted items are visible to admin only) | Item shown convertible but dry-run refuses; 会計 summary omits deleted items | Dry-run is authoritative and definer-checked; the screen labels 「削除済みは管理者のみ表示」. |
| Applicant hard-deletes a converted 受付中 item | Conversion record without an item | No FK by design; V2 uses LEFT JOIN; covered by pgTAP 18 and E2E 10. |
| Result shape changes later | Strict decoder treats success as uncertain | `schema_version` bump rule (7b N4). |

PR8 is complete when 8a and 8b are released and verified, and 8c's checklist,
flip and conversions pass §12.5. The user owns the flip and every production
data write.
