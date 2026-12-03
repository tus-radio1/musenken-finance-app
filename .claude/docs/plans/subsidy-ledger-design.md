# Subsidy items and the club ledger — design proposal

Date: 2026-12-03. Status: proposal for user decision (design only, no code).
Covers: #90 (未執行 deletes linked transactions), #84 (transition
enforcement), #83 (`receipt_received` cannot be saved), #94 (wallet), #65
(non-atomic multi-step writes, R6), and the new requirement "register a
subsidy purchase through 経費申請".

Inputs: `docs/manual/business-flows/flows.md` §3 (confirmed status spec and the
2026-12-03 additional decisions, now merged via PR #89),
`.claude/docs/research/subsidy-status-gap-2026-12.md` (G1–G12), the code paths
cited below, and a Codex (gpt-6.1-sol, read-only) design review whose full
answer is in `.claude/logs/codex/20261203T101943Z-subsidy-ledger-design.md`.
Section 11 records where this design and Codex disagreed and how it was
resolved.

User decisions (authoritative, 2026-12-03):

1. 却下 is reachable only from 受付済.
2. 会計/admin may change status freely, including backward and reopen, after a
   confirmation popup. Where a change could make ledger transactions
   inconsistent, the user is consulted **before implementation**
   (flows.md: 「実装前にユーザーと相談します」).
3. Wallet (金庫/口座) selection only for 会計 and admin.
4. Applicant may delete in 受付中.
5. 未執行 removes the item from the subsidy framework only; the purchase stays
   as an expense in the original group's ledger (club fees may cover it).
6. Applicants need a path to register the actual purchase receipt through the
   normal expense application; actual quantity/price/total may differ from the
   request and from 算定額.

---

## 0. User decisions (2026-12-03) — authoritative, supersede §10 recommendations where they differ

Option A is approved. Answers to §10:

1. **Grant amount** = 算定額 × min(1, 実購入額 / 申請額). If the actual purchase is smaller than the requested amount, the 算定額 shrinks proportionally; if it is larger, the original 算定額 applies. This defines 受領見込み and the expected grant per item. Installments: allowed (recommendation accepted). Rounding of the proportional amount is NOT yet decided (assumption until confirmed: floor to whole yen).
2. 予算残 excludes 算定額 until received; show 受領見込み separately — accepted.
3. **One 会計/admin confirmation is enough** for a 支援課 payment (no second-person check). Drop the two-person confirm step from PR7.
4. 「購入を記録」: the applicant; 会計/admin can always — accepted.
5. Default wallet for 支援課 money: 口座 — accepted.
6. Purchases dated in another fiscal year may be linked — accepted.
7. Migration: past years untouched; current-year legacy items converted one by one after preview — accepted.
8. Moving back from 受領済 keeps the recorded payment (item marked 修正中); refunds to the university are a separate operation — accepted.
9. After 領収書受領済, adding a forgotten receipt requires moving back to 審査通過 (warn-class) — accepted.
10. **Mixed receipts (several items, or subsidy + non-subsidy goods) happen occasionally** — confirms Option A's allocation model.

Earlier decisions (also 2026-12-03): 却下 only from 受付済; 会計/admin may change status freely with a confirmation popup, consult the user on transitions that would leave transactions inconsistent; applicant may delete in 受付中; wallet selection only for 会計/admin.

## 1. Summary / Recommendation

**Option A: purchases and subsidy payments are real `transactions`; a small
allocation table links them to subsidy items. Existing items keep today's
virtual rows (`ledger_mode = 'legacy_virtual'`).**

- **Purchase = an ordinary 経費申請.** One receipt = one expense transaction
  with the normal approval flow (pending → approved → refunded) and wallet
  handling. The form gets an optional "支援金品目への内訳" section; the
  applicant allocates the receipt to one or more of their 審査通過 items. The
  unallocated remainder is a plain club-fee expense on the same row.
- **Allocation = what was actually bought for that item, not what the
  subsidy covers.** Buying ¥12,000 against a ¥10,000 算定額 allocates ¥12,000;
  the ¥2,000 club-fee burden is derived (purchases − received).
- **Subsidy money = a real income transaction** recorded by 会計 when 支援課
  pays, with the actual amount, date and wallet; one payment may be allocated
  across several items. Income counts only once it is confirmed received;
  算定額 not yet received is shown as a separate 受領見込み figure, never in
  予算残, income totals or wallet balances.
- **未執行 changes only the status.** The purchase already exists on its own,
  so nothing in the ledger moves. The app stops deleting transactions.
- **Every derived amount comes from transactions**: actual purchase total and
  received total are sums over links (aggregated per transaction to avoid
  double counting). Stored amounts stay limited to 申請額
  (`requested_amount`) and 算定額 (`approved_amount`).
- **Status changes go through one RPC** (`set_subsidy_status`) with a
  transition table, optimistic concurrency (`version`), and audit inside the
  same DB transaction. Transitions are classed allow / warn / consult /
  forbidden. A "consult" transition stays blocked until the user agrees on the
  procedure: there is no admin override switch.
- **A guard on `transactions`** blocks edits that would bypass the link
  invariants (amount/group/delete after submission to 支援課, wallet set by
  non-会計 users), so the existing edit/delete paths and the Data API cannot
  break them.
- **Migration protects past fiscal years**: legacy items keep their exact
  current formula, and current-year items are converted one by one through a
  preview-and-confirm RPC.

---

## 2. Options compared

| | **A. Real tx + allocation links (recommended)** | B. Keep virtual rows (fix filters) | C. Real tx, N:1 `transactions.subsidy_item_id` |
|---|---|---|---|
| Purchase in ledger | Real expense row from 経費申請 | Virtual row from `actual_amount` typed by 会計 | Real expense row |
| Subsidy income | Real income row when payment confirmed, wallet chosen | Virtual row from 算定額, counted from 審査通過 | Real income row |
| 未執行 (#90) | Nothing to do | Special case: keep virtual expense, drop income | Nothing to do |
| Receipt via 経費申請 (req. 6) | Native | Attachment only; two sources of truth (tx amount vs `actual_amount`) | Native |
| Several receipts for one item | Several links | 会計 sums manually | Several rows with same FK |
| One receipt for several items / mixed goods | One row, several allocations, remainder = club fee | Manual | Split the receipt into several rows (shared file is safe for cleanup, but cross-user reuse needs a server-side copy) and reconcile totals by hand |
| Lump-sum payment from 支援課 | One income row, allocated | n/a | Split income per item |
| Wallet balances | Correct | Wrong (virtual rows have no wallet) | Correct |
| Double counting | None if aggregation is per transaction | Hide/show raw rows by status persists | None |
| Size | Largest (table, guards, ~8 RPCs) | Smallest | Medium |
| Verdict | Recommended | Not recommended | Fallback if mixed receipts are rare |

Codex agrees: once Option C adds "split totals must match the receipt" and
"no double filing of the same receipt" checks, it rebuilds Option A in a
worse place.

---

## 3. Data model

Conceptual DDL (not a migration):

```sql
ALTER TABLE public.subsidy_items
  ADD COLUMN ledger_mode text NOT NULL DEFAULT 'linked'
    CHECK (ledger_mode IN ('legacy_virtual', 'linked')),
  ADD COLUMN version bigint NOT NULL DEFAULT 1,          -- optimistic concurrency
  ADD COLUMN filing_locked boolean NOT NULL DEFAULT false; -- set at 領収書提出済, not cleared by moving status back
-- Migration sets ledger_mode = 'legacy_virtual' for every existing row.

CREATE TABLE public.subsidy_item_links (
  subsidy_item_id  uuid NOT NULL REFERENCES public.subsidy_items(id) ON DELETE RESTRICT,
  transaction_id   uuid NOT NULL REFERENCES public.transactions(id)  ON DELETE RESTRICT,
  role             text NOT NULL CHECK (role IN ('purchase', 'grant')),
  allocated_amount integer NOT NULL CHECK (allocated_amount > 0),
  actual_quantity  numeric CHECK (actual_quantity > 0),     -- optional description
  actual_unit_price integer CHECK (actual_unit_price >= 0), -- optional description
  purchase_note    text,
  created_by uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (subsidy_item_id, transaction_id)
);
CREATE INDEX ON public.subsidy_item_links(transaction_id);
-- RLS on; no direct INSERT/UPDATE/DELETE grants: writes only via RPCs.
```

Invariants (RPCs + constraint trigger):

- `purchase` → `transaction_kind = 'expense'`, `amount < 0`; `grant` →
  `'income'`, `amount > 0`; never a transfer.
- Per transaction: sum of purchase allocations ≤ `abs(amount)`; sum of grant
  allocations = `amount` (a grant row is dedicated to subsidy money).
- All items linked to one transaction share its `accounting_group_id`
  (first version; cross-group receipts/payments are split per group).
- New links only to `linked` items. Integer yen (add `.int()` to the form
  schema; `lib/schema.ts:14` currently has only `.min(1)`).
- Deleted/rejected transactions drop out of derived amounts; the links stay
  as history.

`transactions.subsidy_item_id` stays for legacy rows only; new code never
writes it (two link mechanisms would reintroduce "which one is true").
`subsidy_items.actual_amount` stays as the legacy stored value; for `linked`
items it is derived and removed from the 会計 edit dialog.
`subsidy_items.receipt_url` (the item-level receipt upload in 審査通過) is
retired for `linked` items; the receipt lives on the transaction.

Amount definitions:

| Amount | Source |
|---|---|
| 申請額 | `subsidy_items.requested_amount` (applicant, 受付中) |
| 算定額 | `subsidy_items.approved_amount` (会計, required for → 審査通過) |
| 購入申請額 (unconfirmed) | sum of purchase allocations on `pending` transactions |
| 実購入額 | sum of purchase allocations on confirmed expense transactions (explicit set: `approved`, `refunded`, plus legacy `accepted`/`receipt_received` only when an approval record exists — no "approved or later" ordering, because `received` is an income state) |
| 実受領額 | sum of grant allocations on `received` income transactions |
| 部費負担 | 実購入額 − 実受領額, shown as provisional until 受領済 |
| 受領見込み | 算定額 − 実受領額 (display only) |

---

## 4. Ledger and budget treatment

**Links are a breakdown, never extra ledger rows. Each transaction is counted
exactly once.**

| Place | `linked` items | `legacy_virtual` items |
|---|---|---|
| Group ledger (`synthesizeLedgerRows`) | Purchase and grant rows shown as ordinary transactions regardless of subsidy status; badge 「支援金: {item}」 or 「支援金対象外（未執行）」 | Current virtual synthesis and hiding of FK rows, unchanged for past FYs |
| Budget (`get_budget_usage`) | Purchases: executed/pending like any expense. Grant: income once `received` | Current formula, unchanged for past FYs |
| 受領見込み | Shown next to 予算残, not added to it | Current behaviour (virtual income counted from 審査通過) |
| Wallet balances | Existing rule (non-pending, non-rejected rows count). This design does not switch the app to cash basis | n/a (virtual rows have no wallet) |
| Subsidy detail | Purchases, allocations, 算定額, 実受領額, 部費負担 | `actual_amount`, `approved_amount` |

SQL and TS must aggregate per transaction and test link existence with
`EXISTS` or a pre-aggregated subquery. Joining links and summing
`transactions.amount` double-counts a receipt split across items.

Pre-existing aggregation issues found during this review (separate issue,
not fixed by this design):

- The group-ledger totals (`components/ledger-view.tsx:241-244` →
  `lib/ledger.ts:257`) sum every row, including `pending` and `rejected`,
  while `get_budget_usage` separates executed and pending.
- The club ledger passes current-year rows as the "all years" balance input
  (`components/ledger-view.tsx:246-249`), contrary to the
  `calculateClubLedgerSummary` contract.
- 「部全体」 is its own `club` group; do not duplicate group purchases into
  it. A cross-group wallet view would be a separate read-only report.

---

## 5. Flows

### 5.1 Main path

```mermaid
sequenceDiagram
    actor P as Applicant
    participant F as 経費申請 form
    participant DB as RPCs (one DB transaction each)
    actor K as 会計/admin
    actor K2 as Second 会計/admin
    actor U as 支援課

    K->>DB: set_subsidy_status(→ approved, 算定額)
    P->>F: 「購入を記録」 on an approved item (or 内訳 in a new 経費申請)
    F->>DB: record_subsidy_purchase(tx, allocations)
    DB-->>DB: INSERT expense (pending, wallet unset/default) + links + audit
    K->>DB: decide_linked_purchase(approve, wallet, confirm receipts for item?)
    Note over K,DB: optional combined step: approve AND move item to 領収書受領済<br/>only if every linked purchase of that item is confirmed
    K->>DB: set_subsidy_status(→ receipt_submitted)  [filing_locked = true, snapshot]
    K->>U: submit receipts, claim
    U-->>K: payment (possibly lump sum, possibly < 算定額)
    K->>DB: create_subsidy_grant(amount, date, wallet, allocations) → income pending
    K2->>DB: confirm_subsidy_grant → income received + items paid (reason if < 算定額)
```

### 5.2 Applicant UI

- `/subsidies`, row in 審査通過: 「購入を記録」 opens the transaction form
  prefilled: type = expense and group = item group (both locked), description
  `[支援金] {name}`, amount empty with hint 「算定額 ¥X / 申請額 ¥Y」,
  receipt required. The 内訳 section lists the applicant's other 審査通過
  items in the same group with amount fields, plus optional quantity, unit
  price and note; the remainder is shown as 「部費負担（支援金対象外）」.
- The regular 経費申請 form shows the same optional 内訳 section when the user
  has 審査通過 items.
- The item row shows its linked purchases (date, amount, approval state) and
  「実購入 ¥A / 算定額 ¥B / 差額」. 備考 stays editable in 審査通過 (G6).
- No wallet field for applicants. The server rejects a wallet sent by a
  non-会計 user (decision 3).

### 5.3 会計 UI

- Purchase approval (`/applications`) shows the subsidy badge. It offers
  「承認して領収書確認を完了」 only when every purchase linked to the chosen
  item is confirmed; self-approval stays forbidden even in the combined action.
- `/subsidies/manage`: item detail with purchases and grants;
  「既存の経費申請を紐付け」 for purchases filed before 審査通過
  (会計/admin only).
- The status control lists only the targets the transition table allows. Every
  change opens a confirmation dialog built from an RPC dry-run (class, effects,
  required reason). "consult" targets are shown disabled with the reason.
- 受領 dialog: amount, date, wallet (default per open question Q5), and the
  items the payment covers.

---

## 6. Difference handling

| Case | Handling | Group ledger |
|---|---|---|
| 実購入 < 算定額 | Record actual. 支援課 decides the payment; record what arrives | expense = actual, income = received |
| 実購入 > 算定額 | Allocate the full purchase; do not cap at 算定額 | 部費負担 = actual − received |
| Partial purchase | Record what was bought; confirm "partial" explicitly when moving to 領収書受領済 | as above |
| Nothing bought | → 未執行; no transactions | none |
| Several receipts for one item | One transaction per receipt, each linked | sum |
| One receipt, several items | One transaction, several allocations, sum ≤ total | one row |
| Receipt includes non-subsidy goods | Allocate only the subsidy items; remainder is club fee on the same row | one row, full amount |
| Receipt spans several groups | Split per group (first version); reuse of the same file by another user needs a server-side copy, never relaxed path checks (`lib/receipt-upload.ts:101`) | one row per group |
| Bought before 審査通過, already filed | 会計 links the existing transaction; no re-filing, approval state kept | unchanged |
| Purchase FY ≠ item FY | Allowed; purchase counts in its own FY, grant in its own FY (expense FY comes from the date, `app/actions.ts:261`; item FY is the current year, `subsidies/actions.ts:78`) | split across FYs |
| 算定額 corrected after notice | Update with reason and audit; purchases/grants untouched; consult if already submitted/paid | none |
| Lump-sum payment, one group | One income row, grant allocations sum = payment | one row |
| Lump-sum payment, several groups | Split into per-group income rows in one RPC call; reconcile with the bank total | one row per group |
| 支援課 pays less than 算定額 | Record actual; final payment closes with a reason; if more is expected the item stays 領収書提出済 | lower income |
| Member reimbursed before 支援課 pays | Normal; reimbursement does not wait for the subsidy | unchanged |
| Return/refund after purchase | Record a correction, do not overwrite; consult if already submitted/paid | correction row |
| Purchase rejected by 会計 | Link kept, excluded from derived totals; item cannot reach 領収書受領済 without another confirmed purchase | no expense |
| 未執行 | Status + audit only; links kept as history; badge 「支援金対象外（未執行）」 | expense stays, no income |

---

## 7. Status-change consistency matrix

All changes show a confirmation popup (decision 2). Classes:

- **allow**: agreed normal step, executes after confirmation.
- **warn**: shows the concrete effect, executes after confirmation, never
  changes transactions automatically.
- **consult**: would leave transactions inconsistent or needs a correction
  procedure that is not agreed yet. Blocked in the UI and in the RPC until the
  user decides the procedure. This is the list for decision 2.
- **forbidden**: contradicts a confirmed rule.

| From → To | Effect on purchases / grant | Class |
|---|---|---|
| 受付中 → 受付済 → 申請中 | none | allow |
| 受付済 → 却下 | purchases (if any were pre-linked by 会計) kept | allow; warn if linked purchases exist |
| 受付中 (or any non-受付済) → 却下 | — | **forbidden** |
| 申請中 → 申請拒否 | purchases kept | allow |
| 申請中 → 審査通過 | requires 算定額; no transaction created | allow |
| 審査通過 → 領収書受領済 | requires ≥1 confirmed purchase and no pending purchase for the item; partial purchase confirmed explicitly | allow; precondition failure = blocked with the missing item named |
| 領収書受領済 → 領収書提出済 | `filing_locked = true` + submitted snapshot in audit | allow |
| 領収書提出済 → 受領済 | only through `confirm_subsidy_grant`; status-only change refused | allow (via grant RPC) |
| 審査通過 / 領収書受領済 → 未執行 | none; links kept | allow (reason required) |
| 領収書提出済 → 未執行, no confirmed grant | none; submission record and lock kept | warn |
| Skip forward, e.g. 受付済 → 審査通過 | target preconditions must hold | warn |
| Skip into receipt stages, e.g. 審査通過 → 領収書提出済 | preconditions of skipped steps checked in the same call | warn; consult if unmet |
| Skip to 受領済, e.g. 審査通過 → 受領済 | no real payment recorded | **consult** (status-only change refused) |
| Backward, no grant, e.g. 審査通過 → 申請中/受付済/受付中 | purchases kept; 受領見込み hidden; item group/amount edits blocked while links exist; applicant delete becomes a soft delete that keeps purchases | warn |
| 領収書受領済 → 審査通過 | purchases kept; item awaits re-check; applicant can add a forgotten receipt | warn |
| 領収書提出済 → 領収書受領済 / 審査通過 | `filing_locked` stays; amounts already reported cannot be edited | warn; editing those amounts = consult |
| 却下 / 申請拒否 → working state (reopen) | purchases kept; target preconditions checked | warn |
| 未執行 → 審査通過 / 領収書受領済 (reopen) | previous purchases reused, no double filing | warn |
| 未執行 → 受領済 | no real payment recorded | **consult** |
| Any state with a confirmed grant → 未執行 | payment received but item claims none: cancel or refund decision needed | **consult** |
| 受領済 → any earlier state | payment exists; never auto-deleted or reversed | **consult** (Codex proposal: keep the income and mark the item "修正中"; Q8) |
| Other cross-branch moves, e.g. 審査通過 → 申請拒否 | purchases kept | warn if consistent with grant/submission; consult otherwise |
| Same state resent | no duplicate audit or grant | idempotent |

Transaction-side operations on linked purchases (for multi-item receipts the
strictest item rule applies):

| Item state | Add / change allocation | Reject / delete purchase | Amount / date / receipt change | Group change |
|---|---|---|---|---|
| 受付中 / 受付済 / 申請中 | applicant cannot link; 会計 may pre-link with confirmation | normal rules, links handled atomically | normal + allocation re-check | consult if links exist |
| 審査通過 | applicant: own pending purchases; 会計 also | pending: allowed; confirmed: warn + reason + re-approval | pending: allowed; confirmed: back to re-approval | blocked while linked |
| 領収書受領済 (not submitted) | re-check needed (move item back first) | **consult** (item would lose its verified purchase) | consult | consult |
| 領収書提出済 or `filing_locked` | frozen | frozen | frozen | frozen |
| 受領済 / confirmed grant | frozen | consult | consult | consult |
| 未執行 / 却下 / 申請拒否, no lock, no grant | normal expense; no new links before reopen | normal expense rules | normal | consult (history group) |
| Change touches a past FY's numbers | case by case | case by case | case by case | case by case |

Reimbursement (`approved → refunded`) stays allowed after submission: it does
not change amounts, allocations or receipts.

---

## 8. Atomicity / RPCs (#65)

Common rules (pattern of `create_transfer` and `soft_delete_member`):
`SECURITY DEFINER`, `SET search_path = ''`, schema-qualified names, EXECUTE
revoked from `PUBLIC`/`anon`; actor from `auth.uid()`; role, ownership, group
filing right (`can_file_into_group`) and past-FY rule re-checked inside;
items and transactions locked in a fixed order; `p_expected_status` and
`p_expected_version` compared; audit rows written in the same transaction
(the current `logAuditEvent` is best-effort and is not used here); a
client-generated transaction UUID is the idempotency key for create RPCs;
`p_confirmed` only records that the dialog was shown and never unlocks a
consult transition.

| RPC | Same-transaction guarantee |
|---|---|
| `set_subsidy_status(p_id, p_expected_from, p_expected_version, p_to, p_reason, p_approved_amount, p_dry_run)` → jsonb | transition class, preconditions, `filing_locked`, version bump, audit; dry-run returns class + effects for the dialog; never deletes transactions |
| `record_subsidy_purchase(p_transaction_id, p_purchase jsonb, p_allocations jsonb, p_expected_items jsonb)` | pending expense + all links + audit; caller is applicant of every item (or 会計/admin); items `approved` and `linked`; same group; no wallet from non-会計 |
| `link_existing_subsidy_purchase(p_transaction_id, p_expected_tx_version, p_allocations, p_expected_items)` | 会計/admin; no duplication of the transaction; allocation cap; existing approval kept |
| `update_linked_purchase(p_transaction_id, p_expected_tx_version, p_changes, p_allocations, p_expected_items, p_reason)` | amount and allocations together; confirmed rows go back to re-approval; lock check |
| `decide_linked_purchase(p_transaction_id, p_expected_tx_version, p_decision, p_financial_account_id, p_receipt_confirmations, p_expected_items, p_reason)` | no self-approval, wallet set, approval fields, and optionally → 領収書受領済 for selected items |
| `delete_linked_purchase(p_transaction_id, p_expected_tx_version, p_expected_items, p_reason)` | soft delete of an allowed purchase; derived totals and audit consistent |
| `create_subsidy_grant(p_transaction_id, p_date, p_financial_account_id, p_allocations, p_expected_items, p_receipt_url)` | pending income + grant links + audit; not yet counted |
| `confirm_subsidy_grant(p_transaction_id, p_expected_tx_version, p_item_completions, p_expected_items, p_reason)` | second person sets `received`; items → `paid`; reason required when below 算定額 (Q3 may change this to single-person) |
| `convert_subsidy_to_linked(p_id, p_expected_version, p_verified_transactions, p_expected_report_delta, p_reason)` | migration of one current-FY item with a previewed report delta |

Also required:

- **Guard trigger on `transactions`**: blocks amount/kind/group/delete changes
  on linked purchases when any linked item is locked or paid. It applies to
  会計/admin too (the existing guard returns early for them,
  `20261024100000_…sql:57`, so the new check must sit outside that early
  return). It also rejects `financial_account_id` set by restricted writers
  (#94; today it is in the owner-editable list, `…sql:52`).
- **Subsidy deletion**: applicant delete in 受付中 is kept (decision 4). An
  item with links is soft-deleted, and its purchases remain.
- **`deleteGroupYearData`** (`budget/actions.ts:266`, service role) must check
  links/grants and stop instead of failing on the FK.
- **Receipt retention**: if the submitted snapshot stores receipt paths, add
  it to the cleanup reference check and claim (`lib/receipt-storage.ts:9-37`).
- The old `updateSubsidyStatus` delete path is removed.

---

## 9. Migration

1. **Additive schema first** (links, `ledger_mode`, `version`,
   `filing_locked`, RLS, guards, RPCs). Every existing row becomes
   `legacy_virtual`. The feature stays hidden until a dual-mode app is
   deployed.
2. **Legacy formula preserved** for `legacy_virtual` items, except:
   - `receipt_received` is added to the legacy status filter. Before the fix
     the app could not save this state (G1), so the change should not move
     historical numbers. **Verify with a read-only count per FY before
     shipping.**
   - The legacy 未執行 rule (keep the virtual expense, drop the income) is
     applied **only to the current FY**, with a list of affected items, unless
     the user approves past years (Q7).
3. **Legacy `transactions.subsidy_item_id` rows**: inventory first
   (read-only, user runs it): kind, deleted/rejected, group, amount compared
   with `actual_amount`, coexistence with a virtual row. No automatic
   conversion. Transactions deleted by past 未執行 actions are restoration
   candidates from audit logs, never auto-recreated.
4. **Current-FY conversion, item by item**, via
   `convert_subsidy_to_linked`. The preview shows per-group and per-FY
   expense/pending/income/予算残 and per-wallet balance deltas. Wallets are
   never auto-filled. Rules by status:
   - 受付中/受付済/申請中: easy to convert if no money exists.
   - 審査通過/領収書受領済: match `actual_amount` against real receipts first.
   - 領収書提出済: lock first.
   - 受領済: stay legacy until the real payment (amount, date, wallet) is
     confirmed.
5. **Past FYs stay legacy.** Today "past FY" means `is_current = false`,
   which is not a formal close flag. A `closed_at` close flag can be designed
   later.
6. **Deploy order**: migration → dual-mode app → enable new `linked` items.
   After `linked` items exist, rolling back to an app that ignores
   `ledger_mode` would double-count, so the rollback target must be
   dual-mode-aware. Acceptance check: group report values and wallet balances
   of protected years are identical before and after.

---

## 10. Open questions for the user

Short answers suffice; the recommendation is in brackets.

1. How much does 支援課 pay: min(実購入, 算定額), always 算定額, or case by case? Can a payment arrive in several installments? [record the actual amount; installments allowed]
2. Should 予算残 exclude 算定額 until the money actually arrives, with 受領見込み shown separately? [yes]
3. Must a second 会計/admin confirm the 支援課 payment, or is it final when one 会計 records it? [second person, same as the existing no-self-approval rule]
4. Who may use 「購入を記録」: only the applicant, or any member of the item's group? [applicant; 会計/admin can always do it]
5. Which wallet does 支援課's payment normally arrive in (口座?) [default 口座]
6. May a purchase dated in a different fiscal year be linked to an item? [yes]
7. Existing data: keep all past-year items as they are, apply the 未執行 fix (expense remains) to current-year legacy items only, and convert current-year items one by one after a preview? [yes to all three]
8. If an item is moved back from 受領済, does the recorded payment stay (item marked 修正中), with an actual refund to the university handled as a separate operation? [yes]
9. After 領収書受領済, to add a forgotten receipt, must 会計 first move the item back to 審査通過? [yes, warn-class]
10. Are receipts mixing several subsidy items, or subsidy and non-subsidy goods, common? If they are rare, Option C is acceptable. [proceed with A regardless]

---

## 11. Reconciliation with Codex

| Topic | My draft | Codex | Resolution |
|---|---|---|---|
| Option | A | A, modified | A |
| Allocation meaning | Ambiguous ("eligible part") | Full purchase for the item; remainder only for non-subsidy goods | Codex |
| `received_amount` | Stored column | Derived from confirmed grant links | Codex (one source of truth) |
| Backward moves with purchase links | consult | warn; links are not inconsistent per se | Codex, plus my guards (item group/amount frozen while linked; delete → soft delete) |
| Admin override for consult transitions | `p_override` + reason | None; consult = agree procedure first | Codex (matches flows.md wording) |
| Submission vs status | Lock tied to status | `filing_locked` survives moving back | Codex |
| Grant approval | 会計 records as received | Pending, second person confirms | Open question Q3; default Codex |
| Legacy fixes | Apply `receipt_received`/未執行 fixes to all virtual items | Do not change past FYs | Mixed: `receipt_received` everywhere (G1 made it unreachable; verify with a count), 未執行 fix current FY only |
| "Cash basis" | Whole ledger | Only grant income is deferred; wallet/expense rules unchanged | Codex |
| Combined approve + 領収書受領済 | UI offer, two calls | One RPC with strict per-item conditions | Codex (atomic, still opt-in) |
| Optimistic concurrency | expected status | expected status + `version` | Codex |
| Quantity / unit price | Remarks | Optional link columns, amount authoritative | Codex (user mentioned quantity) |
| Extra risks | ledger totals ignore status | + wallet cumulative bug, guard early-return bypass, `deleteGroupYearData`, receipt route visibility, receipt retention | Added (§4, §8) |

---

## 12. Suggested issue / PR breakdown

Dependency order. Each PR ships its tests (`npm run typecheck`, `npm run
lint`, `npm test`, pgTAP for SQL).

0. **Decision record** (comment on #90): answers to §10, amount definitions,
   transition classes.
1. **PR1 — Status fixes, no ledger model change** (#83, G6, G7, part of #84
   and #90): derive the validation enum from the DB enum, add
   `receipt_received` to the legacy filters (after the count check), stop
   deleting transactions on 未執行, allow 備考 edits in 審査通過, fix the RLS
   for 申請拒否, restrict 却下 to 受付済 in the UI, add the confirmation popup.
2. **PR2 — `set_subsidy_status` RPC** (#84, #65 subsidy part): transition
   table, dry-run dialog, `version`, audit in the same transaction.
3. **PR3 — Wallet control** (#94, parallel with PR2): selector for 会計/admin
   only; DB guard rejects a wallet from restricted writers.
4. **PR4 — Link foundation**: tables and columns, RLS, `transactions` guard,
   dual-mode `synthesizeLedgerRows` / `get_budget_usage` with per-transaction
   aggregation; feature flag off.
5. **PR5 — Purchase path**: `record_subsidy_purchase`,
   `link_existing_subsidy_purchase`, `update_/delete_linked_purchase`,
   `decide_linked_purchase`; 経費申請 内訳 UI, 「購入を記録」, 会計 badge
   and combined approval.
6. **PR6 — Receipt check, submission and 未執行 on the new model**:
   preconditions, `filing_locked` and snapshot, receipt retention.
7. **PR7 — 支援課 payment**: `create_/confirm_subsidy_grant`, lump sums,
   short payments, 受領見込み display (depends on PR3, Q1–Q3, Q5).
8. **PR8 — Current-FY migration**: read-only inventory query, preview, and
   `convert_subsidy_to_linked`.
9. **Separate issue — ledger aggregation**: group totals ignore
   `approval_status`; club wallet balances are not cumulative across years.
