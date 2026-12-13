# Issue #215 — Applicant links own subsidy items when filing an expense

Date: 2026-12-13. Status: investigation + design proposal (no code changed).
Worktree inspected: `/home/yuulis/musenken-finance-app-issue-215`
(branch `feat/issue-215-expense-subsidy-link`, base `origin/develop` e11db19).
All `file:line` references are relative to that worktree.

Issue text: 「経費申請時に、自分が支援金申請した項目の一覧を表示して、申請者側で紐づけられるようにする。
特に、領収書の項目の一部を支援金申請項目として買っている場合に、申請者側で申請時に紐づけられるようにした方が楽そう」
(filed 2026-12-11, one day after the production flag `subsidy_linked_ledger_enabled` was turned on,
per `.claude/STATE.md` PR8 entry).

---

## 0. Headline finding

**The core of the request already exists (PR5, live in production since the flag flip on
2026-12-10).** The regular 経費申請 form already has an optional 「支援金品目への内訳」 section in
which the applicant allocates part of the receipt to their own subsidy items, and the
remainder is shown as 「支援金対象外の経費（部費で負担する部分）」. The gap is that the section is
**hard to discover and narrow**:

- it appears only after the user picks the accounting group, only for expenses, only on
  *new* applications, and only if the user owns at least one item that is
  審査通過 + `linked` + not filing-locked **in that group**
  (`components/transaction-form.tsx:635`, `lib/subsidy-purchase-data.ts:7-11`);
- it starts empty; items are only reachable through a 「品目を追加」 button and a native
  `<select>` (`components/transaction/subsidy-allocation-fields.tsx:15-33`), so there is no
  visible "list of my subsidy items";
- items that are not yet 審査通過, or in another group, are silently absent;
- once filed without a link, the applicant cannot add one later (only 会計/admin can).

So #215 is best treated as a **UX + small-permission follow-up to PR5**, not a new data
model.

---

## 1. Data model (current effective definitions)

### 1.1 Tables

| Object | Definition | Notes |
|---|---|---|
| `subsidy_items.ledger_mode` | `text NOT NULL DEFAULT 'legacy_virtual'`, `CHECK IN ('legacy_virtual','linked')` — `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql:17-21` | Data API inserts get `'linked'` when the flag is on (`…pr4_link_foundation.sql:776-787`, trigger `guard_subsidy_items_ledger_mode`). Since the 2026-12-10 flip, every new item is `linked`. |
| `subsidy_items.filing_locked` | `boolean NOT NULL DEFAULT false` (`…pr4_link_foundation.sql:21`) | Set at 領収書提出済, never cleared (`…:803-807`). |
| `subsidy_item_links` | `…pr4_link_foundation.sql:44-66` | `(subsidy_item_id, transaction_id)` unique; `role IN ('purchase','grant')`; `allocated_amount integer > 0`; optional `actual_quantity`, `actual_unit_price`, `purchase_note` (≤500). |
| Privileges | `…pr4_link_foundation.sql:73-76` | `authenticated` has SELECT only; every write goes through SECURITY DEFINER RPCs. |
| Deferred invariants | constraint triggers `…pr4_link_foundation.sql:740-761` | Re-check links on link/transaction/item changes at commit. |
| Legacy link | `transactions.subsidy_item_id` (pre-#90 FK) | Still read for `legacy_virtual` items only; new code never writes it. |

Cardinality and amounts:

- **One transaction ↔ many items** (several purchase links per transaction) and **one item ↔
  many transactions** (several receipts per item): both allowed by the unique pair key
  (`…pr4_link_foundation.sql:61`).
- **Per-link partial amount**: `allocated_amount` is the actual purchase amount for that
  item, not the subsidy amount. Per transaction, Σ purchase allocations ≤ |amount|
  (`supabase/migrations/20261208140000_subsidy_pr5_purchase_rpcs.sql:1264-1266` on create,
  `:1427-1429` on attach, `:1659-1661` on update). Over-buying beyond 算定額 is allowed.
- Same accounting group required between item and transaction
  (`…pr5_purchase_rpcs.sql:819-826`).

### 1.2 Mixed receipt (subsidy + ordinary goods)

Represented as **one expense transaction for the whole receipt** plus one purchase link per
subsidy item; the unallocated remainder is an ordinary club-fee expense on the same row. The
ledger and budget count the transaction once; links are only a breakdown
(`.claude/docs/plans/subsidy-ledger-design.md` §4; badge breakdown and remainder text at
`components/ledger/subsidy-row-badge.tsx:77`; form remainder at
`components/transaction/subsidy-allocation-fields.tsx:34-39`). An e2e test covers a ¥15,000
receipt with ¥12,000 allocated and ¥3,000 remainder via the 「購入を記録」 path
(`e2e/subsidy-purchase.spec.ts:84-104`).

### 1.3 Double-count history (relevant constraint)

For `legacy_virtual` items the ledger and `get_budget_usage` synthesize virtual
expense/income rows from `actual_amount`/`approved_amount` and *hide the whole real
transaction* that carries `transactions.subsidy_item_id`
(`lib/ledger-subsidy.ts:115-127`,
`supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:31-70`). A real
expense for a legacy item that is *not* tied by that FK is therefore counted twice (virtual
row + real row). Production had one such case fixed by data on 2026-12-09 (FK set on a
refunded ¥30,300 expense), and the flag-on runbook forbids entering 実経費額 before
conversion for the same reason (`docs/manual/subsidy-migration/flag-on-runbook.md`, step 3
of 有効化と移行). `linked` items never produce virtual rows, so this risk does not exist for
them. **Consequence for #215: applicants must never be able to link to `legacy_virtual`
items; those stay with 会計's conversion flow (`convert_subsidy_to_linked`).**

---

## 2. RPCs and authorization (who can link, when)

All RPCs: SECURITY DEFINER, `search_path = ''`, actor = `auth.uid()`, active non-Tier-7
member without pending password change (`…pr5_purchase_rpcs.sql:155-180`), flag required for
new links (`:1142-1144`, `:1346-1348`, `:1637-1639`).

| RPC | Who | Transaction state | Item rule | Ref |
|---|---|---|---|---|
| `record_subsidy_purchase` (new 経費申請 + links, atomic) | Anyone with group filing right; **non-会計 only for own items** | creates `pending` | `linked`, `approved`, same group, not frozen, current FY for non-admin | `…pr5_purchase_rpcs.sql:1100-1310`; own-item check `:1253-1258`; item checks `:781-848` |
| `link_existing_subsidy_purchase` (attach links to an existing expense) | **会計/admin only** | `pending` or confirmed (approval preserved), receipt required, no grant link, no legacy FK | same | `:1314-1480`; role gate `:1343-1345`; tx shape `:1379-1394` |
| `update_linked_purchase` (content + allocations) | Owner only while `pending`; 会計/admin also confirmed (reason + reset to pending) | must **already have** a purchase link | changed items: same as above | `:1485-1755`; link required `:1552-1558`; owner gate `:1559-1563`; reset `:1619-1626` |
| `delete_linked_purchase` (soft delete) | Owner while `pending`; 会計/admin incl. rejected/confirmed (reason) | not refunded | — | `:1757-1895`; owner gate `:1806-1809` |
| `decide_linked_purchase` (approve/reject + optional receipt confirm) | 会計/admin, never own purchase | — | — | `:1898-`; role gate `:1936` |
| `correct_linked_purchase_allocation` | admin only, refunded purchases | — | — | `supabase/migrations/20261208160000_subsidy_pr6_lifecycle.sql:1068` |

Item-state constraints for adding/changing a link (`…pr5_purchase_rpcs.sql:676-830`):

- allowed only in 審査通過 (`approved`) and `ledger_mode = 'linked'` (`:815-822`);
- frozen if `filing_locked`, 領収書提出済, 受領済, or a received grant exists (`:676-697`,
  `:788-795`);
- 領収書受領済 → `subsidy_transition_consult_required` (move back to 審査通過 first,
  `:796-802`);
- past-FY items: admin only (`:832-848`).

These encode user decisions PR5 Q2 = A (「審査通過前の品目への紐付けは行いません」,
`docs/manual/project-status/features.md:248`) and Q3 = B (rejected purchase stays as history,
applicant files a new 経費申請, `.claude/docs/plans/subsidy-pr5-spec.md:11`).

Lifecycle of the expense side:

- **Rejection** by 会計: link kept as history, excluded from derived totals; item stays
  審査通過, so the applicant can link it again from a new 経費申請
  (`subsidy-ledger-design.md` §6, Q3 = B).
- **Withdrawal** by the applicant: soft delete of own pending linked purchase
  (`…pr5_purchase_rpcs.sql:1806-1809`, `:1828-1832`).
- **Edit** by the applicant: own pending linked purchase, content and allocations together
  (`:1559-1563`, `:1640-1645`); allocation list cannot become empty
  (`:344-349`), so "unlink everything" = delete and re-file.
- **After approval**: 会計/admin only, reason required, approval reset to pending
  (`:1619-1626`); refunded → consult (`:1615-1617`).

RLS for reading the applicant's own items: `subsidy_items_select_non_deleted` and the
restrictive `visibility_subsidy_items_select` allow `applicant_id = auth.uid()`
(`supabase/migrations/20261204180000_enforce_read_visibility.sql:311-326`), so any own item
of any status is readable without RLS changes.

---

## 3. Current UI and flows

| Place | File | Behaviour |
|---|---|---|
| 経費申請 `/applications` (new) | `app/(authenticated)/applications/page.tsx:122-130` → `components/transaction-form.tsx` | Passes `subsidyPurchaseEnabled`/`eligiblePurchaseItems`; the form also refetches options on mount (`transaction-form.tsx:191-199`, server action `app/(authenticated)/subsidies/purchase-search-actions.ts:30-40`). |
| 内訳 visibility rule | `components/transaction-form.tsx:635-641` | Shown when editing an already-linked purchase, **or** (new form AND flag on AND type = expense AND (preset OR an eligible item exists in the *selected* group)). |
| Eligible list | `lib/subsidy-purchase-data.ts:6-20` | Own items with `ledger_mode='linked'`, `status='approved'`, `filing_locked=false`, not deleted. **No fiscal-year filter** (the RPC rejects past-FY items for non-admins, `…pr5_purchase_rpcs.sql:832-848`) — minor mismatch. |
| 内訳 fields | `components/transaction/subsidy-allocation-fields.tsx:7-41` | Starts with zero rows (unless preset); 「品目を追加」 adds the first not-yet-used item; per row: item select, 内訳金額, 数量, 単価, 購入メモ; totals and remainder; over-allocation alert. |
| Submit routing | `components/transaction-form.tsx:282-326` | With allocations → `recordSubsidyPurchase` (receipt mandatory, `:309-311`); otherwise `createTransaction`. Changing type/group with allocations is blocked (`:400-402`, `:438-440`). |
| Edit of an unlinked expense | `components/transaction-form.tsx:635` (`!initialData` condition) | No 内訳 section → the applicant cannot add a link after filing. |
| 支援金 `/subsidies` 「購入を記録」 | `app/(authenticated)/subsidies/page.tsx:74-75`, `:173-175`; `components/subsidy/purchase-entry.tsx:7-14` | One entry per eligible item; opens the same form with type/group locked, description `[支援金] 品目名`, first allocation preset (`transaction-form.tsx:189`, `:229-237`). |
| 支援金管理 `/subsidies/manage` | `app/(authenticated)/subsidies/manage/page.tsx:119-124`; `components/subsidy/link-existing-purchase-dialog.tsx` | 会計/admin 「既存の経費申請を紐付け」 and 「購入を記録」 for any applicant's eligible item; permission `lib/roles/permissions.ts:405-407`. |
| Approval / ledger | `components/transaction/linked-decision-dialog.tsx:18-60`; `components/ledger/subsidy-row-badge.tsx:52-77`; `components/applications-table.tsx:239-269` | Badge 「支援金: 品目名」 with breakdown and remainder; approve with wallet and optional per-item receipt confirmation; owner sees the badge on own rows. |

Documented rules: `docs/manual/business-flows/flows.md:448-462` (PR5 section),
`docs/manual/business-flows/by-screen.md:367-373`, `docs/manual/business-flows/by-role.md:257-259`.
**Several of these still say the production flag is `false`** (`flows.md:265`, `flows.md:451`,
`by-role.md:257`, `by-screen.md:373`, `docs/manual/project-status/features.md:258`); that has
been untrue since 2026-12-10 and should be corrected in the #215 PR.

Tests today: e2e covers only the 「購入を記録」 entry for the mixed receipt
(`e2e/subsidy-purchase.spec.ts:84-104`) and flag-off hiding (`:292-302`); there is **no e2e
for the regular `/applications` form path with 内訳**. pgTAP asserts applicants cannot use
`link_existing_subsidy_purchase` (`supabase/tests/database/subsidy_purchase_rpc.test.sql:664-668`).

---

## 4. Gaps against the issue

| # | Gap | Evidence | Severity |
|---|---|---|---|
| G1 | No visible list of "my subsidy items" in the expense form; section hidden until group chosen and only offers a select after 「品目を追加」 | `transaction-form.tsx:635`, `subsidy-allocation-fields.tsx:30-33` | High (this is the issue) |
| G2 | Items not linkable yet (受付中〜申請中, 領収書受領済, other group) are silently absent, so users cannot tell why an item is missing | `subsidy-purchase-data.ts:9-11` | Medium |
| G3 | Applicant cannot link an expense they already filed (forgot, or item reached 審査通過 later); only 会計/admin can | `…pr5_purchase_rpcs.sql:1343-1345`, `:1552-1558`; `transaction-form.tsx:635` | Medium |
| G4 | Eligible list includes past-FY approved items that the RPC will reject for non-admins | `subsidy-purchase-data.ts:7-11` vs `…pr5_purchase_rpcs.sql:832-848` | Low (FY rollover edge) |
| G5 | Manuals state the flag is off | §3 | Low (docs) |

---

## 5. Design options

### Option A (recommended): make the existing 内訳 a visible checklist; no schema change

Scope: UI + one read helper. RPCs, RLS and data model unchanged; `record_subsidy_purchase`
already enforces every security rule the issue needs (own items, own new expense, 審査通過,
same group, allocation ≤ receipt, receipt required, flag on).

1. **Read helper** (`lib/subsidy-purchase-data.ts`): `readApplicantExpenseSubsidyItems(auth)`
   returning the actor's own, non-deleted, **current-FY**, active-status items
   (`SUBSIDY_ACTIVE_STATUSES`, `lib/status-display.ts:140-147`) with `ledger_mode`,
   `filing_locked`, `accounting_group_id`, amounts, version. Keep
   `readEligiblePurchaseItems` for `/subsidies` but add the current-FY filter (G4).
2. **Pure classifier** (`lib/subsidy-purchase.ts`):
   `classifyExpenseSubsidyItem(item, selectedGroupId)` →
   `linkable | not_yet_approved | receipt_under_review | locked | legacy | other_group`, each
   with a short Japanese hint (e.g. 「審査通過後に紐付けできます」「会計グループが違うため別の経費申請に分けてください」
   「旧方式の品目は会計が紐付けます」「領収書確認中のため会計に相談してください」). Mirrors
   `…pr5_purchase_rpcs.sql:781-830`; the RPC stays the authority.
3. **Form panel** (refactor `SubsidyAllocationFields` into a checklist variant, used only on
   the new-expense path; the linked-edit and manager dialogs keep the current component):
   - Shown whenever flag on, type = expense, not Tier 7, and the user has ≥1 active item —
     **before** a group is chosen. Title 「あなたの支援金申請（この領収書に含まれる品目を選択）」.
   - One row per item: checkbox (enabled only when `linkable`), name, status label, 申請額 /
     算定額 hint; when checked, 内訳金額 (required, blank by default) and a collapsible
     数量・単価・購入メモ.
   - Checking an item while no group is selected sets the form group to the item's group;
     items of other groups are then disabled with the hint (one receipt = one group rule,
     `…pr5_purchase_rpcs.sql:819-826`). Changing group with checked items keeps today's
     「先に内訳を削除してください」 guard.
   - Totals: 領収書の金額 / 支援金品目の合計 / 支援金対象外の経費（部費で負担する部分）; over-allocation
     alert as today. Submission routing unchanged (`transaction-form.tsx:282-326`).
4. **Accountant side**: no change. Approval dialog, ledger badge, 「既存の経費申請を紐付け」,
   allocation edit with reason/re-approval, and admin correction already cover review,
   edit and override.
5. **Docs**: update the stale flag sentences and describe the checklist in
   `docs/manual/business-flows/{flows,by-screen,by-role}.md`.

Size: ~4 files of app code + tests; no migration; ships as an app-only release (no
`deploy-db` approval).

### Option B (add-on, depends on Q3): applicant links an already-filed own pending expense

Adds G3 on top of Option A.

- **Migration** `supabase/migrations/20261215100000_issue215_applicant_link_existing.sql`
  (must sort after the latest on develop at merge time; latest today is
  `20261214100000_issue86_accounting_group_type.sql`): `CREATE OR REPLACE FUNCTION
  public.link_existing_subsidy_purchase` with the same signature, replacing the role gate at
  `…pr5_purchase_rpcs.sql:1343-1345` by:
  - 会計/admin: unchanged behaviour;
  - otherwise allowed **only if** `v_tx.created_by = v_actor` AND
    `v_tx.approval_status = 'pending'` AND every item in the union of current and proposed
    allocations has `applicant_id = v_actor` (else `subsidy_purchase_permission_denied`);
  - all existing checks remain: flag on, visibility, `can_file_into_group`, current FY,
    expected tx version, expense/amount < 0/no transfer/no legacy FK/no grant link, receipt
    present, item `approved`+`linked`+not frozen+same group, Σ ≤ |amount|, item locks in id
    order, audit row in the same transaction. Preserve grants (`REVOKE … FROM PUBLIC, anon`,
    `GRANT EXECUTE … TO authenticated`) and add a post-condition `DO` block like earlier
    subsidy migrations.
  - Why this RPC rather than `update_linked_purchase`: it is link-only (no content change),
    already validates the tx shape for a first link, and keeps content edits and linking
    as two independent atomic operations; `update_linked_purchase` deliberately requires an
    existing link (`:1552-1558`) and its tests assume that.
- **App**: on `/applications`, for an own pending unlinked expense with a receipt, a row
  action 「支援金品目に紐付け」 opening a dialog with the same checklist (items limited to the
  transaction's group); server action reuses `linkExistingSubsidyPurchase`
  (`app/(authenticated)/subsidies/purchase-actions.ts:56`) with a relaxed app-level gate
  (`canLinkExistingPurchase` stays for the manager search; add an owner check).
- After linking, the row is a linked purchase, so the ordinary edit path is replaced by
  `update_linked_purchase` (already handled by `components/applications-table.tsx:239-240`).

Security notes for B: no new table privilege; links still only via DEFINER RPC; applicant
cannot touch others' transactions or items, cannot preserve an approval (pending only), and
cannot link legacy items (double-count guard in §1.3).

### Not recommended

- **Linking before 審査通過** (受付中〜申請中): reverses PR5 Q2 = A, and the status classifier,
  receipt confirmation and filing snapshot all assume links on approved items. Only if the
  user explicitly wants it (Q2), and then as a separate design.
- **Per-line receipt items** (modelling each receipt line): heavier than needed; the
  per-link amount already represents the mixed receipt.

---

## 6. Test plan

Vitest

- `classifyExpenseSubsidyItem`: every status × ledger_mode × filing_locked × group
  combination (happy, boundary, each disabled reason).
- Form panel (Testing Library): list renders before group selection; checking an item sets
  the group; other-group items disabled; blank amount blocks submit; remainder and
  over-allocation; submit with checked items calls `recordSubsidyPurchase` with matching
  `expected_items`; no checked items calls `createTransaction`; flag off / Tier 7 hides the
  panel; income hides the panel.
- Read helper: current-FY filter, own items only (mocked Supabase).
- (B) row action visibility: own + pending + unlinked + receipt only; server action owner
  gate.

pgTAP (B only; new file `supabase/tests/database/subsidy_applicant_link_existing.test.sql`)

- Applicant links own pending expense to own approved linked item → ok, audit row
  `link_existing_subsidy_purchase`, `approval_preserved = false`, tx stays pending.
- Refused: another member's expense; another member's item (also mixed own+other);
  approved/refunded/rejected expense; item not approved, `legacy_virtual`, filing-locked,
  領収書受領済, other group, past FY; over-allocation; flag off; Tier 7; expense without
  receipt; income; transfer; tx with legacy FK; tx with grant link; stale version.
- Intentional change: `subsidy_purchase_rpc.test.sql:664-668` ("applicants cannot attach
  existing expenses") is rewritten to target a transaction the applicant did not create
  (and a confirmed one) — the denial still exists, only its scope narrows. Record this in
  the PR as a deliberate expectation change, not a weakening.
- Function attributes: definer, `search_path=''`, authenticated-only execute (reuse
  `subsidy_purchase_rpc.test.sql:156-173` pattern).
- Concurrency: extend `scripts/test-subsidy-purchase-concurrency.sh` with applicant link vs
  会計 approve on the same tx (expect one conflict, no lost update).

E2E (Playwright)

- `/applications` → 新規: panel lists two own approved items and one 申請中 item (disabled with
  hint); check two, amounts 8,000 + 4,000 on a 15,000 receipt, remainder 3,000; DB shows one
  pending tx −15,000 and two links.
- Selecting an item auto-selects its group; an item from another group is disabled.
- 会計 approves the purchase and sees the breakdown (reuse existing approval spec helpers).
- (B) member files a plain expense, then links it from the row action; 会計 sees the badge.

Commands: `npm run lint`, `npm run typecheck`, `npm test`, `supabase test db --local` (B),
`npx playwright test e2e/subsidy-purchase.spec.ts`.

---

## 7. Open product questions (recommended default in brackets)

1. **Which items does the list show?** Only linkable ones, or all of the applicant's active
   current-year items with the non-linkable ones greyed out and a reason?
   [All active current-FY items, non-linkable greyed with a reason.]
2. **Linking before 審査通過**: may an applicant link a purchase to an item still in
   受付中/受付済/申請中 (bought before approval)? This reopens PR5 Q2 = A.
   [No; show 「審査通過後に紐付けできます」. 会計 can link later with 「既存の経費申請を紐付け」.]
3. **Linking after filing** (Option B): may the applicant link their own already-filed
   経費申請 while it is still 受付中 (pending)? After approval only 会計 would do it.
   [Yes, pending only.]
4. **Other members' items on the same receipt**: may the applicant also link items applied
   for by another member? [No; own items only. 会計 links the others, or each member files
   their own receipt.]
5. **Receipt spanning several accounting groups**: keep "split into one 経費申請 per group"?
   [Keep.]
6. **Default 内訳金額 when an item is checked**: blank, or prefilled (e.g. 算定額 or the
   remaining receipt amount)? [Blank; it is the actual purchase price, and prefill invites
   entering the subsidy amount by mistake.]
7. **Scope of this issue**: Option A only, or A + B in one PR? [A first as an app-only
   release; B as a second PR with the migration, if Q3 = yes.]

---

## 8. Risks

- Users may confuse 内訳金額 (actual price) with 算定額 (subsidy amount). Mitigation: label
  「この品目に支払った金額」 and keep 申請額/算定額 as reference text only.
- Option B changes a security-relevant RPC; mitigated by keeping every existing check, the
  pending + own-tx + own-items gate, and the pgTAP matrix above. DB release needs the
  Production approval on the `deploy-db` job.
- Legacy items must stay unlinkable by applicants (double count, §1.3); the classifier and
  the unchanged RPC item check (`…pr5_purchase_rpcs.sql:815-822`) both enforce this.
- Migration timestamp collisions with parallel sessions: re-check the latest migration on
  develop right before merging.
