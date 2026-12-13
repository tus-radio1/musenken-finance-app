# Issue #215 PR B — applicant links after filing, and links before 審査通過

Date: 2026-12-13. Status: design (read-only investigation; no code, migration or
data changed). Builds on `.claude/docs/plans/issue-215-expense-subsidy-link.md`
(PR A = checklist panel + pure classifier `classifyExpenseSubsidyItem`, being
implemented in the same worktree).

Worktree inspected: `/home/yuulis/musenken-finance-app-issue-215` (base
`origin/develop` e11db19). All `file:line` references are relative to it.
`PR5 =` `supabase/migrations/20261208140000_subsidy_pr5_purchase_rpcs.sql`,
`PR5c =` `…/20261208150000_subsidy_pr5_purchase_write_guards.sql`,
`PR6a =` `…/20261208160000_subsidy_pr6_lifecycle.sql`,
`PR6c =` `…/20261208170000_subsidy_pr6_linked_item_guards.sql`,
`PR4 =` `…/20261208100000_subsidy_pr4_link_foundation.sql`.
Effective definitions were confirmed on the local DB (one overload each of
`record_subsidy_purchase`, `link_existing_subsidy_purchase`,
`update_linked_purchase`, `subsidy_purchase_assert_items_allocatable`,
`update_own_subsidy_item`, `set_subsidy_status`,
`classify_linked_subsidy_status`; no migration after PR8 redefines them).

---

## 0. Decisions and assumptions

Binding user decisions:

- **D1** The applicant may link their **own pending (受付中)** 経費申請 to subsidy
  items after filing. After approval only 会計/admin (unchanged).
- **D2** The applicant may link purchases to their own items **before 審査通過**
  (受付中 / 受付済 / 申請中). This reverses PR5 Q2 = A
  (`docs/manual/project-status/features.md:248`,
  `.claude/docs/plans/subsidy-pr5-spec.md:10`).
- **D3** 会計 may link at any item status, not only 審査通過 (interpreted in §2.3).

Assumed defaults (not asked): applicants link **own items only**; one 経費申請
per accounting group (I4 invariant, `PR4:619-628`).

Not changed: the double-count rule. `legacy_virtual` items are never linkable by
anyone (I6 invariant `PR4:637-646`, `subsidy_purchase_assert_items_allocatable`
`PR5:807-830`). Reason, stated plainly: the ledger and `get_budget_usage` build
virtual expense/income rows for a legacy item from its `actual_amount` /
`approved_amount` and hide only real transactions tied through the old
`transactions.subsidy_item_id` column
(`lib/ledger-subsidy.ts:115-127`,
`…/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:31-70`). A real expense
attached through `subsidy_item_links` is not hidden, so it would be counted a
second time next to the virtual row. Legacy items reach the link model only
through 会計's `convert_subsidy_to_linked` (PR8), which reconciles that first.

---

## 1. What the code does today (relevant facts)

| Fact | Evidence |
|---|---|
| Item-state rule for any added/changed/removed allocation: `ledger_mode='linked'` AND `status='approved'`, same group | `subsidy_purchase_assert_items_allocatable` `PR5:807-830`; called by record `PR5:1262`, link_existing `PR5:1425`, update_linked `PR5:1631`, admin correction `PR6a:1206` |
| Frozen: `filing_locked`, `receipt_submitted`, `paid`, received grant → `subsidy_purchase_locked`; `receipt_received` → `subsidy_transition_consult_required` | `PR5:676-697`, `PR5:781-805` |
| Past-FY items: admin only | `PR5:832-848` |
| `link_existing_subsidy_purchase` is 会計/admin only | role gate `PR5:1343-1345`; tx shape `PR5:1379-1394` (expense, amount<0, no transfer, no legacy FK, no grant link, pending or confirmed); receipt required; refunded = first attach only `PR5:1419-1423` |
| `record_subsidy_purchase` non-会計: own items only | `PR5:1253-1258` |
| `update_linked_purchase` owner: own pending tx; added/changed items must be own | `PR5:1560-1563`, `PR5:1638-1645` |
| `decide_linked_purchase` (approve/reject/refund) checks only "mutable" (not frozen / not 領収書受領済), **not** the approved-status rule | `PR5:2015-2017` |
| Combined receipt confirmation only for items in `approved` | `confirm_linked_item_receipt` `PR6a:233-235`; UI offers it only when `item.status === "approved"` `components/transaction/linked-decision-dialog.tsx:86` |
| Linked items never produce virtual rows; the purchase is a normal expense counted once | `lib/ledger-subsidy.ts:1-8`; budget `…pr4_budget_usage_dual_mode.sql:44-56` (no link condition on `tx_rows`) |
| Status classifier for linked items: O5 (pre-approval → receipt stage = consult), O6 (→ 受付中 with any purchase link = consult) | `PR6a:366-375` |
| Rejection paths: only 受付済→却下 and 申請中→申請拒否 are `allow` (reason required); links are kept with warning `linked_purchases_preserved` | `PR6a:376-386`, `PR6a:402-407`, `PR6a:444-446` |
| `set_subsidy_status` (linked branch) locks the item's linked transactions FOR SHARE, then the item FOR UPDATE, and refuses if the link set changed in between | `PR6c:436-463` |
| Data API guard: on a linked item that has any link, group / applicant / FY / 申請額 cannot change (`subsidy_item_linked_content_locked`); live non-rejected links block soft delete | `PR6c:90-127` |
| That guard skips trusted callers — including the SECURITY DEFINER `update_own_subsidy_item`, which lets the applicant change `accounting_group_id` and `requested_amount` of a **受付中** item | guard `PR6c:96-100`; allowed keys `PR5c:126-131` |
| Applicant hard-deletes own 受付中 item (RLS policy) | `…/20261022140000_add_subsidy_items_delete_own_pending.sql:19-25`; app `app/(authenticated)/subsidies/actions.ts:322-345` |
| `subsidy_item_links.subsidy_item_id` FK is `ON DELETE RESTRICT` | `PR4:45` |
| Ledger badge: "excluded" style only when every linked item is 未執行 | `components/ledger/subsidy-row-badge.tsx:35-41` |
| No notification system exists (only Sentry) | `grep -ril notif app lib components` |

Why pre-approval links were refused so far is purely the PR5 Q2 = A decision; no
DB invariant depends on it. The places that encode it are exactly
`subsidy_purchase_assert_items_allocatable` and the O5 comment in the
classifier. O5 itself (no *skip* from a pre-approval status straight into a
receipt stage) stays valid and is kept.

---

## 2. Status matrix

### 2.1 Item status × actor (adding, changing or removing a purchase link)

"Own" = applicant of the item is the actor. Expense-side conditions are in §2.2.
Every allowed cell still requires: flag on, `ledger_mode='linked'`, same
accounting group, not deleted, item in the current FY (admin exempt),
Σ allocations ≤ receipt.

| Item status | Applicant (own item) | 会計 | admin | Why |
|---|---|---|---|---|
| 受付中 `pending` | **allow (new)** | **allow (new)** | **allow (new)** | D2/D3. UI notice: subsidy not decided; if refused, the purchase stays a club-fee (部費) expense. |
| 受付済 `accounting_received` | **allow (new)** | **allow (new)** | **allow (new)** | same |
| 申請中 `application_in_progress` | **allow (new)** | **allow (new)** | **allow (new)** | same; the application is already with 支援課, the purchase evidence is only used later |
| 審査通過 `approved` | allow | allow | allow | unchanged |
| 領収書受領済 `receipt_received` | deny (consult) | deny (consult) | deny (consult) | Receipt evidence and the partial-purchase acknowledgement were fixed at entry; 受領済→提出済 does not re-ask the acknowledgement (`PR6a:332`). Move the item back to 審査通過 (existing `warn` transition, reason), link, re-confirm. |
| 領収書提出済 `receipt_submitted`, or `filing_locked` | deny (locked) | deny (locked) | deny (locked) | Filing snapshot already sent to 支援課; T6/T7 freeze the transactions (`PR4:505-520`). Post-filing fixes = admin correction of refunded purchases only. |
| 受領済 `paid` / received grant | deny (locked) | deny (locked) | deny (locked) | Payment received; never changed in place. |
| 却下 `rejected` | deny | deny | deny | Terminal: no subsidy will be paid, so a new link carries no meaning. Reopen first (却下 → working state is a `warn` transition) if the decision changes. |
| 申請拒否 `application_rejected` | deny | deny | deny | same |
| 未執行 `unexecuted` | deny | deny | deny | Terminal; PR6 design "no new links before reopen" (`.claude/docs/plans/subsidy-ledger-design.md`, transaction-side table). Reopen to 審査通過 first. |
| any status, `legacy_virtual` | **never** | **never** | **never** | Double count (§0). |
| another member's item | deny | allow | allow | assumed default "own items only" |
| past-FY item | deny | deny | allow | unchanged (`PR5:832-848`) |

So D3 ("会計 any status") reduces, in practice, to "会計 may also link at
受付中 / 受付済 / 申請中". The remaining statuses are refused for 会計 as well,
for the reasons in the table; this is open question Q1.

Removal of an existing link follows the same item rule (removed items are part
of `v_changed`, `PR5:1425`, `PR5:1631`), so a link to a 却下 / 申請拒否 / 未執行
item can only disappear by deleting the purchase (see Q4).

### 2.2 Expense (transaction) status × actor

| Expense status | Applicant (creator) | Applicant (not creator) | 会計 / admin |
|---|---|---|---|
| pending, no links | **link_existing (new)**, or update after the first link | deny | link_existing (unchanged) |
| pending, already linked | update_linked_purchase (unchanged path; item rule now wider) | deny | link_existing or update_linked |
| approved (confirmed) | deny (D1) | deny | link_existing preserves approval (confirmation checkbox); update_linked resets to pending with reason |
| refunded | deny | deny | link_existing first attachment only; afterwards admin correction |
| rejected | deny | deny | deny (PR5 Q3 = B: history; file a new 経費申請) |
| deleted, income, transfer, legacy FK, grant-linked, no receipt | deny | deny | deny |

Self-involvement: 会計 linking their own expense or own item is allowed as
today; approval of a purchase they created is still refused for everyone
(`PR5:1982-1984`).

### 2.3 Compact form (for the user)

```
Item status          Applicant(own, own pending 経費申請)   会計          admin
受付中/受付済/申請中   allow (new)                            allow (new)   allow (new)
審査通過              allow                                  allow         allow
領収書受領済          consult: return item to 審査通過 first (everyone)
領収書提出済/固定/受領済  locked (everyone)
却下/申請拒否/未執行    deny: reopen the item first (everyone)
旧方式(legacy)        never (double count)
Expense: applicant = own + pending only; 会計/admin = pending or approved (approval kept), refunded = first attach only; rejected = nobody
```

---

## 3. What pre-approval links do to the rest of the system

| Area | Effect of a purchase linked to a 受付中〜申請中 item | Action |
|---|---|---|
| Ledger totals, budget usage, wallet balances | None. Linked purchases are counted once as real expenses regardless of item status (`lib/ledger-subsidy.ts:1-8`; budget `tx_rows` has no link filter). | none |
| Approval of the purchase (`decide_linked_purchase`) | Works: only "mutable" is checked (`PR5:2015-2017`). Receipt confirmation is not offered for non-審査通過 items (`linked-decision-dialog.tsx:86`). | dialog notice (§5.4) |
| 申請中 → 審査通過 | No link check; 算定額 set independently; over-buying stays allowed. | none |
| 審査通過 → 領収書受領済 | Pre-approval links count as evidence like any other (`subsidy_linked_receipt_evidence` `PR6a:154-206`): needs ≥1 confirmed, 0 pending, 0 invalid; partial acknowledgement vs 申請額. | none |
| Filing snapshot | Includes confirmed purchases only (`PR6a:557-578`); unaffected. | none |
| O5 skip (pre-approval → 領収書受領済/提出済) | Stays consult. | keep |
| O6 (→ 受付中 with links) | Now reachable more often: 会計 can no longer send a 受付済/申請中 item that has links back to 受付中. | Q3 |
| Item rejection (受付済→却下, 申請中→申請拒否) | Allowed with reason; links kept; warning `linked_purchases_preserved`. Purchase stays a normal club expense; can still be approved/refunded. | keep + flag (§3.1) |
| Applicant edits of a 受付中 item (`update_own_subsidy_item`) | Group change passes the RPC (guard skipped for definer, `PR6c:96-100`) and then fails at commit with the deferred I4 error (23514, `PR4:619-628`) → generic error. 申請額 change passes silently. | DB change §4.3; Q2 |
| 会計 edits of a pre-approval item (Data API) | Group / 申請額 locked once any link exists (`PR6c:105-111`). | Q2 |
| Applicant deletes own 受付中 item | Hard DELETE fails with FK 23503 (`PR4:45`) → generic 「申請の削除に失敗しました」. | app pre-check + message (§5.5) |
| 会計 soft-deletes the item | Refused while live non-rejected purchases are linked (`PR6c:113-118`). | none (already explicit) |
| Notifications | None exist. | none |
| Generated types | No signature changes. | verify only |

### 3.1 Item later rejected / withdrawn / amount changed — options

| Option | Behaviour | Assessment |
|---|---|---|
| **A. Keep links and flag (recommended)** | Links stay as history; the purchase is shown as 「支援金対象外（却下）」/「（申請拒否）」; it remains an ordinary club-fee expense and can be approved/refunded as usual. | Matches the existing rule for 未執行 (`PR6a:459-461`, badge `subsidy-row-badge.tsx:35-41`) and PR6 "links kept" everywhere. Money is already correct: linked purchases are counted once as real expenses. No refunded purchase is ever rewritten. |
| B. Auto-detach on rejection | `set_subsidy_status` deletes the item's links. | Rewrites purchases the item does not own: a refunded purchase would change in place, which PR5 Q1 = A forbids; a purchase whose only link was this item would become linkless mid-flight; loses the audit trail of what the applicant intended; adds transaction writes to a status RPC whose effect contract is `transactions: unchanged` (`PR6a:486-489`). Not recommended. |
| C. Block the transition while links exist | 会計 must clean links before recording 却下/申請拒否. | 却下/申請拒否 are external facts (支援課's decision). Blocking their recording makes the item state lie. Not recommended. |

Withdrawal: there is no "withdrawn" status; an applicant withdraws a 受付中 item
by deleting it, which the FK blocks while links exist (§5.5). Amount change:
申請額 only matters as the partial-purchase baseline at entry into 領収書受領済
(`PR6a:331-335`), and 算定額 has no relation to `allocated_amount`, so neither
change invalidates a pre-approval link (Q2 decides whether 申請額 stays editable).

---

## 4. Database design

### 4.1 Migration

`supabase/migrations/20261216100000_issue215_pre_approval_purchase_links.sql`
(latest on `origin/develop` is `20261214100000_issue86_accounting_group_type.sql`;
another session adds `20261215100000`. Re-check immediately before merge — the
new file must sort after every migration on develop/staging.)

One `BEGIN; … COMMIT;` with:

1. **`private.subsidy_purchase_assert_items_allocatable(uuid[], uuid)`** —
   `CREATE OR REPLACE`, same signature. Replace `si.status IS DISTINCT FROM
   'approved'` with `NOT (si.status = ANY (ARRAY['pending','accounting_received',
   'application_in_progress','approved']::public.subsidy_status[]))`; keep the
   ledger-mode and group checks and their error codes. Update the header comment
   (“Q2 reversed by #215”). Restate `OWNER TO postgres` and
   `REVOKE ALL … FROM PUBLIC, anon, authenticated, service_role`.
   Effect: record / link_existing / update_linked / admin correction accept
   pre-approval items; actor rules stay in each RPC. Applicants already can only
   touch own items in record (`PR5:1253-1258`) and update (`PR5:1638-1645`).
2. **`public.link_existing_subsidy_purchase(uuid, integer, jsonb, jsonb)`** —
   `CREATE OR REPLACE` with the full PR5 body, except:
   - remove the role gate at `PR5:1343-1345`; keep `v_privileged := v_is_admin OR
     v_is_accounting`;
   - after the tx `FOR UPDATE` + visibility check, add for `NOT v_privileged`:
     `v_tx.created_by IS DISTINCT FROM v_actor OR v_tx.approval_status <> 'pending'`
     → `subsidy_purchase_permission_denied` (42501) — same wording/precedence as
     `update_linked_purchase` `PR5:1560-1563`;
   - for `NOT v_privileged`, after computing `v_current`: if `v_current <>
     '[]'::jsonb` → `subsidy_purchase_state_invalid` (applicants change an
     existing breakdown through `update_linked_purchase`, which already handles
     it; keeps the new surface to first attachment only);
   - after `subsidy_purchase_lock_items`, for `NOT v_privileged`: every id in
     `v_union` must have `applicant_id = v_actor` → `subsidy_purchase_permission_denied`
     (checked under the item lock, like `PR5:1253-1258`);
   - audit metadata: add `'actor_scope', CASE WHEN v_privileged THEN 'manager' ELSE 'owner' END`;
   - everything else verbatim: flag check, input parsing, `can_file_into_group`,
     FY rules, expected tx version, tx-shape rule, receipt required, refunded
     first-attach rule, mutable / allocatable / year checks, Σ ≤ |amount|,
     single version bump, `subsidy_purchase_bump_items`, result shape, exception
     mapping (40P01/40001 → 55000).
   Restate owner, `REVOKE ALL … FROM PUBLIC, anon, authenticated, service_role`,
   `GRANT EXECUTE … TO authenticated`.
3. **`public.update_own_subsidy_item(uuid, subsidy_status, jsonb)`** —
   `CREATE OR REPLACE` with the PR5c body verbatim plus, after the PR5c receipt
   check (`PR5c:120-125`): if `v_item.ledger_mode = 'linked'` AND
   `private.subsidy_item_has_links(v_item.id)` AND the patch changes
   `accounting_group_id` to a different value → `subsidy_item_linked_content_locked`
   (42501). If Q2 = "lock", the same check also covers `requested_amount`.
   Purpose: a clear early error instead of the deferred 23514 at commit.
4. **Only if Q2 = "allow 申請額 before 審査通過" (recommended)**:
   `private.guard_subsidy_items_linked_content()` — `CREATE OR REPLACE`; compare
   `requested_amount` only when `OLD.status NOT IN ('pending',
   'accounting_received','application_in_progress')`. Group / applicant / FY stay
   locked at every status. The PR6a review S2 protection (申請額 fixed in
   領収書受領済) is unaffected.
5. **Only if Q3 = "allow sending back"**: `private.classify_linked_subsidy_status`
   O6 narrowed to `p_from NOT IN ('accounting_received','application_in_progress')`
   (full-body restate). Recommended answer is "no", so this step is normally absent.
6. Post-condition `DO $assert$` block: exactly one overload of
   `link_existing_subsidy_purchase` and `update_own_subsidy_item`;
   `prosecdef` true and `proconfig` contains `search_path=""` for the public RPCs;
   owner `postgres`; `has_function_privilege('anon', …, 'EXECUTE')` false and
   `('authenticated', …)` true; private helper not executable by
   `authenticated`. **Do not** copy the PR5/PR6 "flag must be false" assertions:
   production has the flag on since 2026-12-10.

No table, column, index, policy or enum change.

### 4.2 RPC behaviour after the migration

| RPC | Change |
|---|---|
| `record_subsidy_purchase` | none in body; pre-approval items accepted via helper; own-item rule unchanged |
| `link_existing_subsidy_purchase` | applicant branch (own pending tx, no current links, own items); pre-approval items for everyone |
| `update_linked_purchase` | none in body; owner may add/remove pre-approval own items on own pending purchase |
| `delete_linked_purchase`, `decide_linked_purchase` | none |
| `correct_linked_purchase_allocation` (admin) | none in body; pre-approval items accepted for kept/added pairs |
| `set_subsidy_status` / classifier | none (unless Q3) |
| `update_own_subsidy_item` | early refusal of group change on a linked item with links (+ 申請額 if Q2 = lock) |
| `confirm_linked_item_receipt` | none; stays 審査通過-only |
| PR8 conversion | none; a legacy pre-approval item is still converted without purchases (`…/20261209100000_subsidy_pr8_conversion.sql:205-220`); after conversion the applicant can link it |

### 4.3 RLS

No change. Applicants already read their own items at any status
(`…/20261204180000_enforce_read_visibility.sql:311-326`) and the links/items of
their own transactions; `subsidy_item_links` stays SELECT-only for
`authenticated` (`PR4:73-76`). All writes remain inside the definer RPCs.

### 4.4 Audit

Every mutation already writes one `db_rpc` audit row in the same transaction
(`PR5:957-984`) with `items_before` / `items_after` (`{id, status, version}`), so
the item status at link time — including pre-approval — is recorded without new
fields. New: `actor_scope` in `link_existing_subsidy_purchase` metadata, so an
applicant self-link is distinguishable from a 会計 link.
`lib/audit-log-display.ts` can label `actor_scope = owner` as 「申請者が紐付け」
and show 「審査前の品目」 when an `items_before` status is pre-approval.

### 4.5 Concurrency

Lock order is unchanged: transaction `FOR UPDATE` first, then items `FOR UPDATE`
in id order (`PR5:724-744`); `set_subsidy_status` takes linked transactions
`FOR SHARE` then the item, and re-checks the link set (`PR6c:436-463`).

| Race | Outcome |
|---|---|
| Applicant link_existing vs 会計 ordinary approval (`updateTransactionStatus`, Data API, `app/actions.ts:525-545`) — link first | 会計's UPDATE waits on the row lock, then `guard_subsidy_purchase_direct_writes` sees links and raises `subsidy_purchase_rpc_required` (`PR5c:26-54`); 会計 reloads and uses the linked approval dialog. |
| same — approval first | Applicant's RPC waits on `FOR UPDATE`, then fails the expected-version check (55000 `subsidy_purchase_conflict`); with a fresh version it fails the owner-pending gate (42501). |
| Applicant link vs 会計 `set_subsidy_status` (e.g. 受付済→却下) | Link first → status RPC sees a changed link set → `subsidy_status_conflict`; status first → link RPC re-reads the item after its lock → `subsidy_status_conflict` (expected items) or `subsidy_purchase_state_invalid`. No deadlock: same tx→item order. |
| Applicant link vs 会計 link_existing on the same tx | Second waits on the tx lock, then version conflict 55000. |
| Applicant link vs applicant item edit (`update_own_subsidy_item`, item `FOR UPDATE` only) | Serialized on the item row; a group change after the link is refused (§4.1 step 3); before the link, the link RPC fails the group check. |

`updateTransactionStatus` returns the generic 「ステータス更新に失敗しました」 for
`subsidy_purchase_rpc_required`; map that key to the existing
`purchaseErrorMessage("subsidy_purchase_rpc_required")` text (small app fix).

### 4.6 Generated types and deploy

- No signature change → `lib/database.types.ts` must be unchanged; verify with
  `npx supabase@2.120.0 gen types typescript --local` (CI version) and an empty
  diff.
- Backward compatible with the currently deployed app: the old app never calls
  `link_existing_subsidy_purchase` as an applicant and lists only 審査通過 items;
  the new `update_own_subsidy_item` refusal maps to an existing message
  (`lib/subsidy-status.ts:191`, `:292-304`). App and migration can ship in the
  same PR; the `deploy-db` job (after app/db/e2e) needs the Production approval.

---

## 5. Application design

### 5.1 Classifier (`lib/expense-subsidy-items.ts`, from PR A)

- `pending` / `accounting_received` / `application_in_progress` become
  `linkable`, with a non-blocking notice:
  `{ linkable: true, notice?: "pre_approval" }`, message
  「審査前の品目です。支援金が出なかった場合、この購入は部費で負担します」.
- `receipt_received` keeps `receipt_consult`
  (「領収書受領済のため会計に相談してください」); `receipt_submitted` /
  `filing_locked` keep `locked`; `legacy` keeps 「会計が移行処理を行う品目です」;
  terminal statuses `unavailable`.
- Remove `not_yet_approved` from `ExpenseSubsidyBlockReason`.
- Keep the classifier the single client-side mirror of
  `subsidy_purchase_assert_items_allocatable` + mutable + year rules; the RPC
  stays authoritative.

### 5.2 Item lists (`lib/subsidy-purchase-data.ts`)

- `readEligiblePurchaseItems` (applicant `/subsidies` 「購入を記録」) and
  `readEligibleManagerPurchaseItems` (manager dialogs): status filter
  `in (pending, accounting_received, application_in_progress, approved)`
  instead of `eq('status','approved')`; keep `ledger_mode='linked'`,
  `filing_locked=false`, current FY for non-managers.
- `readApplicantExpenseSubsidyItems` (PR A) unchanged; the classifier decides.
- The linked-edit path of `components/transaction-form.tsx` (existing own pending
  linked purchase) must offer the same widened list.

### 5.3 Row action on `/applications` (D1)

- New permission helper in `lib/roles/permissions.ts`:
  `canLinkOwnExpenseToSubsidy(access, tx, actorId)` = not Tier 7, flag on,
  `tx.created_by === actorId`, `approval_status === "pending"`, expense
  (`amount < 0`, not transfer), no `subsidy_link`, no legacy
  `subsidy_item_id`, current FY. `canLinkExistingPurchase` stays 会計/admin for
  the manager dialog.
- Action label 「支援金品目に紐付け」 in the desktop table
  (`components/applications-table.tsx`, next to edit/delete) and the mobile card.
- Without a receipt, the action is disabled with
  「領収書を添付してから紐付けてください」 (RPC: `subsidy_receipt_required`).
- Dialog `components/transaction/link-own-expense-dialog.tsx`: reuses PR A's
  `SubsidyLinkChecklist` with `selectedGroupId = tx.accounting_group_id` fixed
  (no group switch; other-group items disabled with the PR A hint),
  `receiptAmount = |tx.amount|`, blank 内訳金額. Shows 領収書の金額 / 支援金品目の合計 /
  支援金対象外の経費（部費で負担する部分）. Submit → existing server action
  `linkExistingSubsidyPurchase` (`app/(authenticated)/subsidies/purchase-actions.ts:56`)
  with `expected_tx_version = tx.version`, `expected_items` from the listed
  status/version. On `subsidy_purchase_conflict` / `subsidy_status_conflict`
  close and `router.refresh()` (same as `link-existing-purchase-dialog.tsx:48`).
- After success the row is a linked purchase; further changes use the existing
  linked-edit path (`applications-table.tsx:239-240`).
- Server action needs no new gate (RPC is authoritative); add the owner check
  only to decide UI visibility.

### 5.4 会計 side

- `/subsidies/manage` 「既存の経費申請を紐付け」 and 「購入を記録」 now also appear for
  受付中 / 受付済 / 申請中 items (via §5.2). In the dialog
  (`components/subsidy/link-existing-purchase-dialog.tsx`) show the item status
  and the pre-approval notice.
- Approval dialog (`components/transaction/linked-decision-dialog.tsx`): when any
  linked item is pre-approval, show 「審査前の支援金品目を含みます。支援金が出なかった
  場合、この購入は部費で負担します」; receipt confirmation remains 審査通過 only.
- Status-change dialog: no code change; the existing warning
  `linked_purchases_preserved` appears for 却下/申請拒否 — extend its Japanese text
  to 「紐付いた購入は残り、部費の負担になります」 when the target is 却下/申請拒否.

### 5.5 Badges, errors, deletion

- `getSubsidyRowBadge` (`components/ledger/subsidy-row-badge.tsx:35-41`): excluded
  style when **every** linked item is 未執行 / 却下 / 申請拒否; label
  「支援金対象外（却下）」「支援金対象外（申請拒否）」 when all share one status,
  otherwise 「支援金対象外」 (未執行 keeps its current label). In the details list,
  append the status label to pre-approval items (e.g. 「（受付済）」).
- Applicant delete of own 受付中 item (`app/(authenticated)/subsidies/actions.ts`):
  pre-check links (fail closed on read error) and return
  「経費申請が紐付いているため削除できません。経費申請の内訳から外すか、経費申請を取り下げてください」;
  also map a 23503 on `subsidy_item_links_subsidy_item_id_fkey` to the same text.
- Applicant group change of a linked 受付中 item: message for
  `subsidy_item_linked_content_locked` already exists; if Q2 = allow, reword the
  applicant-facing variant to 「購入が紐付いている申請の会計グループは変更できません」.

---

## 6. Tests

### 6.1 pgTAP

New file `supabase/tests/database/subsidy_issue215_pre_approval_links.test.sql`:

- **Allow/deny matrix** over all 10 statuses × {applicant `record_subsidy_purchase`,
  applicant `link_existing_subsidy_purchase` on own pending tx, 会計
  `link_existing_subsidy_purchase`, applicant `update_linked_purchase` adding the
  item} (plus `legacy_virtual` and `filing_locked` variants): expected
  ok / `subsidy_purchase_state_invalid` / `subsidy_purchase_locked` /
  `subsidy_transition_consult_required`, built as one table compared in a single
  `is(… string_agg of mismatches …, NULL)` like `subsidy_linked_lifecycle.test.sql:330-357`.
- **Applicant link_existing denials**: another member's tx; own approved / rejected /
  refunded / deleted tx; tx already linked; another member's item (and mixed
  own + other); other group; past-FY tx and item; flag off; Tier 7; no receipt;
  income; transfer; legacy FK; grant-linked; stale tx version; over-allocation.
- **Applicant link_existing success**: tx stays pending, one version bump, link row
  `created_by = actor`, audit row with `_rpc.name = link_existing_subsidy_purchase`,
  `actor_scope = owner`, `approval_preserved = false`.
- **Lifecycle**: link at 受付済 → 申請中 → 審査通過 (算定額) → 会計 approves with
  receipt confirmation → item 領収書受領済 (pre-approval links count as evidence).
- **Rejection keeps links**: 受付済→却下 with links succeeds with reason, warning
  `linked_purchases_preserved`, links unchanged, purchase still approvable, and
  `get_budget_usage` totals equal before/after.
- **`update_own_subsidy_item`**: group change on a linked 受付中 item with links →
  `subsidy_item_linked_content_locked` (not 23514); 申請額 change per Q2.
- **Guard** (if Q2 = allow): 会計 Data API 申請額 change on a linked 受付済 item with
  links succeeds; on 審査通過 / 領収書受領済 still refused.
- **Function attributes**: definer, `search_path=''`, single overload, no
  anon/PUBLIC execute (pattern `subsidy_purchase_rpc.test.sql:156-173`).

Existing assertions that must be rescoped (deliberate expectation changes from D1/D2,
to be stated in the PR body; not weakening, because each denial is kept with a
narrower scope and the new behaviour is asserted positively in the new file):

| Location | Today | Change | Why not weakening |
|---|---|---|---|
| `supabase/tests/database/subsidy_purchase_rpc.test.sql:418-421` | applicant `record` on item 05 (`pending`) → `subsidy_purchase_state_invalid`, "Q2 = A" | Add fixture item 21 with status `rejected` (and one `unexecuted`) and assert the same error on it; rename to "terminal item cannot receive purchases". The pending-item case moves to the new file as a success. | The state rule still exists; D2 moved its boundary. Terminal statuses remain refused and are asserted. |
| `subsidy_purchase_rpc.test.sql:664-668` | applicant (A) `link_existing` on own pending tx 01 → `subsidy_purchase_permission_denied`, "applicants cannot attach existing expenses" | Target tx 02 (created by B, approved) and a new own approved tx; same expected error; rename "applicants cannot attach other members' or confirmed expenses". | D1 allows exactly the old case; the denial for every other tx shape stays and is broadened in the new file. Leaving the old call would also *succeed* and change tx 01's version, breaking the following `link1` assertions (`:669-678`). |
| `subsidy_linked_lifecycle.test.sql:338`, `:421-424` | O6 matrix | Unchanged unless Q3 = allow (then exempt `f IN ('A','I')`). | — |
| `subsidy_linked_item_guards.test.sql:203-219`, `:274-277` | 申請額 locked with links | Fixtures are 審査通過 / 領収書受領済 → still locked if Q2 = allow; add pre-approval cases in the new file. | unchanged assertions |

### 6.2 Concurrency (`scripts/test-subsidy-purchase-concurrency.sh`)

Add (local DB only; flag toggled as the script already does):

9. Applicant link_existing (A) vs 会計 Data API approval (B) → B fails with
   `subsidy_purchase_rpc_required`; extend `race` to accept a 42501 key.
10. 会計 approval (A) vs applicant link_existing with the pre-A version (B) → B
    `subsidy_purchase_conflict`.
11. Applicant link_existing to a 受付済 item (A) vs 会計 `set_subsidy_status`
    受付済→却下 (B) → B `subsidy_status_conflict`; reversed order → link loses with
    55000; no class-40 errors.
12. Applicant link_existing (A) vs 会計 link_existing on the same tx (B) → B
    `subsidy_purchase_conflict`.

### 6.3 Vitest

- `classifyExpenseSubsidyItem`: every status × ledger_mode × filing_locked × group;
  pre-approval → linkable with notice; terminal → unavailable; legacy → legacy.
- `canLinkOwnExpenseToSubsidy`: each condition false → hidden.
- Link-own-expense dialog: fixed group, blank amounts block submit, remainder,
  expected payload to `linkExistingSubsidyPurchase`, conflict → refresh.
- `getSubsidyRowBadge`: 却下 / 申請拒否 / mixed / pre-approval detail suffix.
- Data readers: widened status filter, current-FY for applicants
  (`tests/actions/subsidy-purchase-form-options.test.ts` pattern).
- Applicant delete pre-check and 23503 mapping; `updateTransactionStatus` maps
  `subsidy_purchase_rpc_required`.

### 6.4 E2E (`e2e/subsidy-purchase.spec.ts`)

- Member files a plain expense with receipt, then 「支援金品目に紐付け」 to own 受付済
  item; notice visible; DB has one link; 会計 sees the badge and the pre-approval
  notice and approves.
- New-expense checklist: a 受付中 item is checkable with the notice.
- 会計 moves a linked item 受付済→却下; ledger badge 「支援金対象外（却下）」.

Commands: `npm run lint`, `npm run typecheck`, `npm test`,
`supabase test db --local`, `bash scripts/test-subsidy-purchase-concurrency.sh`,
`npx playwright test e2e/subsidy-purchase.spec.ts`, types diff (§4.6).

---

## 7. Manual docs (Japanese)

- `docs/manual/project-status/features.md`: new #215 PR B entry; annotate `:248`
  (「審査通過前の品目への紐付けは行いません」) as changed by #215.
- `docs/manual/business-flows/flows.md:448-462`: applicant link after filing;
  pre-approval links; rejection keeps links and the purchase becomes 部費負担;
  stale flag sentence at `:451` (if PR A has not fixed it).
- `docs/manual/business-flows/by-screen.md:367-377`: `/applications` row action,
  manager dialogs at pre-approval statuses, badge wording.
- `docs/manual/business-flows/by-role.md:257-268`: applicant rights (own pending
  経費申請, own items, 受付中〜審査通過); 会計 「審査通過前には紐付けません」 at `:259`
  removed; item-edit lock wording per Q2; O6 wording per Q3.
- `docs/manual/security/visibility-policy.md:71`: applicant may attach own pending
  expense to own items; pre-approval allowed; legacy never.

---

## 8. Open product questions (recommended answer first)

1. **What 「会計はどの状態でも紐付け可」 covers.** Recommended: 受付中・受付済・申請中・
   審査通過 only. 領収書受領済 stays "return to 審査通過 first" (otherwise the receipt
   check already done would silently become stale); 提出済・受領済 stay locked
   (what was sent to 支援課 must not change); 却下・申請拒否・未執行 need a reopen
   first; 旧方式 items never (double count).
2. **申請額 edits on a pre-approval item that already has linked purchases.**
   Recommended: allow while 受付中・受付済・申請中 (applicant in 受付中, 会計 in all
   three); lock from 審査通過 on, as today. 申請額 only matters when the receipt is
   confirmed. Alternative: lock as soon as a purchase is linked (simpler, but the
   applicant must unlink to fix a typo). Group change stays locked either way.
3. **Sending a linked item back to 受付中.** Recommended: keep it blocked in PR B
   (会計 can still correct the item or move it to 申請中/却下). Alternative: allow
   from 受付済/申請中 with a warning — needs the classifier and its 400-case test
   matrix changed.
4. **When the item is 却下/申請拒否.** Recommended: keep the links as history, show
   「支援金対象外（却下）」, the purchase stays a normal 部費 expense (same as 未執行).
   Not recommended: automatic unlinking (would rewrite reimbursed purchases) or
   blocking the 却下 record.
5. **Removing every link (turn the 経費申請 back into a plain expense).** Recommended:
   not in PR B; to drop the only link the applicant deletes the pending 経費申請 and
   files again. Add later if 却下 cases with a sole link become common.

---

## 9. Risks

- **Security-relevant RPC widened** (`link_existing_subsidy_purchase`). Mitigation:
  owner + pending + first-attachment + own-items gate under the tx and item locks,
  all PR5 checks kept, pgTAP denial matrix, `actor_scope` audit.
- **Product reversal of PR5 Q2 = A**: purchases now exist against items that may
  be refused. Money stays correct (linked purchases are always ordinary expenses);
  the risk is user confusion → notices in form, approval dialog and badges.
- **Helper change is global**: `subsidy_purchase_assert_items_allocatable` also
  feeds admin correction (`PR6a:1206`); pre-approval items become acceptable there
  too (consistent, but call it out in review).
- **Hidden path via `update_own_subsidy_item`** (definer bypasses the PR6c guard):
  fixed for group change in §4.1 step 3; if Q2 = lock, 申請額 must be added too or
  the applicant can still change it.
- **Item deletion blocked by FK** surfaces as a generic error until §5.5 lands.
- **Migration timestamp collision** with the parallel session's `20261215100000`;
  re-check order on develop before merging.
- **Do not reintroduce the "flag must be false" assertion** from PR5/PR6 headers
  (would fail `deploy-db` in production).
- Verification gap: the analysis is from code; no rolled-back experiment was run
  against fixtures. The pgTAP file in §6.1 is the proof.

## 10. Implementation order

1. Migration (§4.1) + new pgTAP file + rescoped assertions; `supabase test db --local`.
2. Concurrency cases (§6.2).
3. Classifier/readers (§5.1–5.2), row action + dialog (§5.3), 会計 notices (§5.4),
   badges/errors (§5.5); vitest.
4. E2E; manual docs; types diff; PR body lists the deliberate test expectation
   changes and the PR5 Q2 reversal.

---

## Addendum: user decisions 2026-12-13

### A.0 Decisions

| # | Decision | Effect on this design |
|---|---|---|
| Q1 | 会計 scope = 受付中〜審査通過 (as recommended) | §2 matrix stands unchanged. |
| Q2 | 申請額 editable before 審査通過 even with links: applicant while 受付中, 会計 while 受付中/受付済/申請中; group change stays locked; close the `update_own_subsidy_item` bypass | §4.1 step 3 (group only) + step 4 (guard relaxation) are **in**. |
| Q3 | **Against recommendation:** allow sending a linked item from 受付済/申請中 back to 受付中 — **in PR B** | §A.1 |
| Q4 | Keep links + 「支援金対象外（却下）／（申請拒否）」 badge; no auto-unlink, no block (as recommended) | §3.1 option A, §5.5. |
| Q5 | **Against recommendation:** "remove all links" (linked 経費申請 → plain expense) — **in PR B** | §A.2 |

Important discovery while sizing Q3: the **effective** `private.classify_linked_subsidy_status`
is the PR6a body rewritten in place by PR7 through anchored text replacement
(`…/20261208180000_subsidy_pr7_grants.sql:1290-1430`, pattern
`pg_get_functiondef` → `replace` → `EXECUTE`, fail-closed on a missing anchor).
Restating the PR6a source would silently drop PR7's grant rules. The effective
O6 line (local DB dump) is:

```sql
ELSIF p_to = 'pending' AND v_purchase_link_count + v_historical_grant_count > 0 THEN
```

### A.1 Q3 — 受付済/申請中 → 受付中 with purchase links

**Who:** unchanged — `set_subsidy_status` is 会計/admin only (`PR6c:266-270`);
the applicant cannot move statuses. Current-FY rule for 会計, admin for past FY.
The transition is `warn`, so a **reason is required** (base matrix cells A→P and
I→P are `W`, `subsidy_linked_lifecycle.test.sql:300-301`; reason rule
`PR6a:402-407`). Warnings shown: `linked_purchases_preserved`, `reopen_item`.

**Classifier change** (only O6 narrows; everything else identical):

```sql
ELSIF p_to = 'pending' AND (
  v_historical_grant_count > 0
  OR (v_purchase_link_count > 0
      AND p_from NOT IN ('accounting_received'::public.subsidy_status,
                         'application_in_progress'::public.subsidy_status))
) THEN
```

- Still consult: 審査通過 / 領収書受領済 / 未執行 / 却下 / 申請拒否 → 受付中 with
  purchases (confirmed purchases and receipt evidence may exist there); any
  source with grant history (unchanged N2 rule); filing-locked items (O2 runs
  earlier and A/I items are never filing-locked — the lock is set only on entry
  into 提出済, and 提出済→A/I is consult).
- Mechanism: anchored replace in the migration, PR7 style — read
  `pg_get_functiondef(regprocedure)`, strip `\r`, require `strpos(old) > 0`
  else `RAISE`, `EXECUTE replace(...)`, then assert the new text is present.
  Owner/ACL are kept by `CREATE OR REPLACE`; restate them anyway.

**App mirror:** `lib/subsidy-status.ts:80` becomes
`to === "pending" && (context.hasGrantLinks || (context.hasPurchaseLinks && from !== "accounting_received" && from !== "application_in_progress"))`.
The status dialog needs no other change; add Japanese text for the case:
「紐付いた購入はそのまま残ります。受付中の間、申請者は申請額などを編集できます（会計グループは変更できません）」.

**Interactions:**

| With | Behaviour |
|---|---|
| Q2 申請額 edit | In 受付中 the applicant edits through `update_own_subsidy_item` (申請額 allowed, group refused because links exist — §4.1 step 3); 会計 edits through the Data API under the relaxed guard (§4.1 step 4). 申請額 is only the baseline at entry into 領収書受領済, so the edit cannot invalidate an existing acknowledgement (none exists before 審査通過). |
| Links / purchases | Unchanged; pending purchases stay approvable; the applicant may add/remove pre-approval links (§2). Item deletion by the applicant stays blocked by the FK (§5.5 message) — the applicant must first drop the item from the breakdown, or use "remove all links" (§A.2). |
| Filing snapshot | None: A/I sources are never filing-locked; snapshots exist only from 提出済. |
| Notifications | None exist; the 受付中 status and the 編集 button on `/subsidies` are the signal. The reason is in the audit row only (see open question N3). |
| Concurrency | `set_subsidy_status` already locks the item's linked transactions FOR SHARE, then the item, and refuses a changed link set (`PR6c:436-463`). vs applicant link/unlink → one side gets 55000. vs applicant `update_own_subsidy_item`: it requires the expected status, so an edit prepared before the send-back fails as stale until reload. No new lock order. |

**Tests (sized):**

- `supabase/tests/database/subsidy_linked_lifecycle.test.sql`: the 400-case
  matrix expectation gets one rule change — line `WHEN p.t = 'P' AND p.link_count > 0`
  becomes `… AND p.f NOT IN ('A', 'I')`. **4 cells** change (A→P and I→P in the
  `links` and `grant` scenarios; the `grant` scenario carries `link_count = 1`,
  and grant history comes from the real fixture, which has none). The O6 spot
  checks at `:421-424` (from 審査通過) stay. Add ~6 assertions: A→P and I→P with
  links → `warn/true/` with reason, `warn/false/subsidy_reason_required` without;
  RPC execution on a new 受付済 fixture with a pending linked purchase → applied,
  links untouched, warnings `["linked_purchases_preserved","reopen_item"]`;
  grant-history fixture A→P still consult. RPC check at `:601-603` (item 10,
  審査通過) unchanged.
- `tests/lib/subsidy-status-linked.test.ts:163-169` ("every move into 受付中 a
  consult once purchases are linked (Q3 = A)"): rows A and I column P become `.`
  for `hasPurchaseLinks`; the `hasGrantLinks` case at `:183-189` is unchanged.
  ~2 edited expectations + 2 new cases.
- New pgTAP (in the PR B file): after A→P the applicant changes 申請額 (ok) and
  group (`subsidy_item_linked_content_locked`).
- Rescoping statement for the PR body: the old Q3 = A expectations are narrowed by
  user decision; the consult remains for every source at or after 審査通過, for
  terminal sources, and for grant history, all still asserted.

### A.2 Q5 — remove all links ("紐付けをすべて外す")

**Rule (safest that fits PR5 Q1 = A):**

| Purchase state | Applicant (creator) | 会計 / admin |
|---|---|---|
| pending | allow, own items only, no reason | allow, reason optional |
| approved (confirmed, not refunded) | deny (D1) | allow, **reason required**, confirmation checkbox; approval handling = open question N1 |
| refunded | deny | deny → `subsidy_transition_consult_required`; admin uses the existing 「紐付けを訂正」 (`correct_linked_purchase_allocation`, which can already remove every link of a refunded purchase, `docs/manual/business-flows/flows.md:475`) — reimbursed purchases are never rewritten by this RPC (PR5 Q1 = A) |
| rejected / deleted | deny (history, PR5 Q3 = B) | deny |

Item conditions (strictest item wins, all linked items checked):

| Item status | Result | Why |
|---|---|---|
| 受付中 / 受付済 / 申請中 / 審査通過 | allow | evidence not yet confirmed |
| 却下 / 申請拒否 | allow | subsidy never existed; this is the user-initiated way out of Q4's kept links |
| 未執行 | consult | PR6 keeps these links for a later reopen ("previous purchases reused"); 会計 reopens first |
| 領収書受領済 | consult | the receipt confirmation counted this purchase; move the item back to 審査通過 first (same rule as §2.1) |
| 提出済 / filing_locked / 受領済 / received grant | locked | filed or paid |
| past FY | admin only | PR2 rule |

**RPC:** new `public.unlink_subsidy_purchase(p_transaction_id uuid,
p_expected_tx_version integer, p_expected_items jsonb, p_reason text) RETURNS jsonb`,
SECURITY DEFINER, `search_path = ''`, owner postgres, EXECUTE to `authenticated`
only. A dedicated RPC rather than an empty set in `update_linked_purchase`:
the shared parser `subsidy_purchase_parse_allocations` rejects `[]`
(`PR5:344-349`) and is also used by record / link / correction, so accepting
`[]` there widens four RPCs; `update_linked_purchase` and its tests assume the
transaction keeps a link (`PR5:1552-1558`); and a separate operation name gives
a distinct audit event and app gate. Body (modelled on `delete_linked_purchase`
`PR5:1757-1895`):

1. `subsidy_purchase_actor()`; parse expected items and reason. No feature-flag
   requirement (removal, like delete/update removal, works with the flag off).
2. Transaction `FOR UPDATE`; visible; must have purchase links else
   `subsidy_purchase_not_found` (a repeated call is therefore not-found, the app
   refreshes). Non-privileged: `created_by = actor` and `pending` else
   `subsidy_purchase_permission_denied`. `can_file_into_group`, FY rules, expected
   version.
3. State: refunded → consult; not pending and not confirmed → state_invalid;
   confirmed and reason missing → `subsidy_reason_required`.
4. Lock items in id order (`subsidy_purchase_lock_items`), re-read current
   allocations (conflict if changed), `subsidy_purchase_check_expected`,
   `subsidy_purchase_assert_items_mutable` (locked / 領収書受領済), new check
   `unexecuted` → consult, `subsidy_purchase_assert_items_year`; non-privileged:
   every item own else permission_denied.
5. `DELETE FROM subsidy_item_links WHERE transaction_id = … AND role = 'purchase'`;
   one `UPDATE transactions` (`subsidy_purchase_revision + 1`, plus approval
   fields per N1) → exactly one version bump; `subsidy_purchase_bump_items(ids)`.
6. Audit `unlink_subsidy_purchase`, action `UPDATE`: old allocations →
   `'[]'`, metadata `reason`, `approval_preserved` / `reapproval_required`,
   `affected_item_ids`, `items_before`, `items_after`, `actor_scope`.
7. Result via `subsidy_purchase_result('unlink_subsidy_purchase', …)`; same
   exception mapping (40P01/40001 → 55000).

The deferred link invariants return early when no link remains (`PR4:570-572`),
and the direct-write guard then treats the row as an ordinary expense
(`PR5c:44-49`), so later edits use the normal paths. The receipt stays on the
transaction.

**Ledger / budget / wallet:** no change in amounts or rows — same transaction,
same amount. Display only: the 「支援金: …」 badge disappears. If N1 resets the
approval, the wallet balance changes until re-approval, because
`get_wallet_balances` counts `approved` (`…/20261210120000_issue67_wallet_balances.sql:62`)
while the budget does not (both `pending` and `approved` are in its pending
column).

**Receipt evidence:** an item in 領収書受領済 is refused (consult). For an item in
審査通過, removing a pending or approved purchase only lowers future evidence;
the later 審査通過→領収書受領済 check recomputes it.

**UI and wording:**

- Permission helper `canUnlinkSubsidyPurchase(access, tx, actorId)` in
  `lib/roles/permissions.ts`: purchase link present; creator + pending, or
  会計/admin + pending/approved; never refunded/rejected/transfer; not Tier 7.
- Entry points: `/applications` row (desktop table and mobile card) and the
  ledger row action menu, next to the existing edit/delete of linked purchases.
  Label 「支援金の紐付けを外す」.
- Confirm dialog: title 「支援金の紐付けをすべて外しますか」; body
  「この経費申請から、次の支援金品目への紐付けをすべて外します。経費申請は通常の経費（部費で負担）として残ります。」
  + item list with 内訳金額; approved purchase adds a required 理由 field and the
  N1 text (「承認は保持されます」 or 「承認は取り消され、もう一度承認が必要になります」);
  button 「紐付けを外す」.
- Server action `unlinkSubsidyPurchase` via `executePurchase`; add the operation
  to `PURCHASE_OPERATIONS` (`lib/subsidy-purchase.ts:52`) and a strict zod schema.
  Error keys are all existing ones. Audit display (`lib/audit-log-display.ts`):
  「支援金の紐付けをすべて外す」.
- **Generated types change** (new function): regenerate `lib/database.types.ts`
  with `npx supabase@2.120.0 gen types typescript --local`.

**Tests:**

- pgTAP `supabase/tests/database/subsidy_unlink_purchase.test.sql` (~35
  assertions): allow — applicant own pending (items 受付中 / 審査通過 / 却下),
  会計 pending, 会計 approved with reason, admin past FY; deny — other member's
  transaction, applicant on approved, refunded (consult), rejected, no links
  (not found), item 領収書受領済 (consult), 未執行 (consult), filing-locked /
  提出済 / 受領済 (locked), another member's item for an applicant, stale tx
  version, stale item version, missing reason on approved, Tier 7. Postconditions:
  zero purchase links, one version bump, revision bumps, one audit row,
  `get_budget_usage` unchanged, owner's plain Data API edit now succeeds,
  function attributes.
- Concurrency (`scripts/test-subsidy-purchase-concurrency.sh`): unlink vs
  `decide_linked_purchase` approve; unlink vs `set_subsidy_status`
  審査通過→領収書受領済; unlink vs applicant link_existing on the same transaction;
  each → exactly one success, the other 55000, no class-40.
- Vitest: permission helper matrix, dialog (reason required only for approved),
  schema, audit label.
- E2E: applicant unlinks own pending 経費申請, badge disappears, row editable as a
  plain expense; 会計 unlinks an approved one with reason.

### A.3 Full migration / RPC change list (PR B)

| # | Object | Kind | PR |
|---|---|---|---|
| 1 | `private.subsidy_purchase_assert_items_allocatable` | restate: accept 受付中/受付済/申請中/審査通過 | B1 |
| 2 | `public.link_existing_subsidy_purchase` | restate: applicant branch (own pending tx, first link, own items), `actor_scope` | B1 |
| 3 | `public.update_own_subsidy_item` | restate PR5c body + refuse group change on a linked item with links | B1 |
| 4 | `private.guard_subsidy_items_linked_content` | restate: 申請額 free while OLD.status ∈ 受付中/受付済/申請中; group/applicant/FY always locked | B1 |
| 5 | `private.classify_linked_subsidy_status` | anchored replace of the O6 line (PR7 pattern) | B1 |
| 6 | post-condition `DO` block | overload counts, definer, search_path, ACL, new O6 text present; **no** flag-false assertion | B1 |
| 7 | `public.unlink_subsidy_purchase` | new RPC + ACL + post-condition | B2 |

Unchanged: `record_subsidy_purchase`, `update_linked_purchase`,
`delete_linked_purchase`, `decide_linked_purchase`, `correct_linked_purchase_allocation`
(inherit #1), `set_subsidy_status`, RLS, tables, enums.

Migrations: B1 `20261216100000_issue215_pre_approval_purchase_links.sql`,
B2 `20261217100000_issue215_unlink_subsidy_purchase.sql` (re-check ordering
against develop before each merge).

### A.4 Size and split

| Part | SQL | pgTAP | App + vitest | E2E/docs |
|---|---|---|---|---|
| B1 (pre-approval links, applicant link, Q2, Q3/O6, badges) | ~550 lines (two ~190-line restates + guard + helper + anchored replace + asserts) | new file ~350 lines; rescopes at `subsidy_purchase_rpc.test.sql:418-421`, `:664-668`, `subsidy_linked_lifecycle.test.sql` (1 rule, 4 cells, +6), | ~9 files, ~500 lines; `subsidy-status-linked.test.ts` 2 edits + cases | 3 scenarios; 5 manual pages |
| B2 (unlink) | ~220 lines | new file ~250 lines | ~6 files, ~300 lines, types regen | 2 scenarios; 3 manual pages |

Recommendation: **split into B1 and B2**, merged in that order, each with its own
`deploy-db` Production approval. B1 already touches four security-relevant
functions and two existing test suites; B2 adds a new write RPC and a types
change. Separately each stays reviewable, and B1 delivers the user-visible part
of #215 without waiting for the unlink design review. B2 does not depend on B1
technically, but its "却下 item → unlink" path and wording assume B1's badges.

Implementation order:
1. B1 migration + pgTAP (new file, rescopes, O6 matrix) → `supabase test db --local`.
2. B1 concurrency cases 9-12.
3. B1 app: classifier/readers, `/applications` link action, 会計 notices,
   `lib/subsidy-status.ts` O6 mirror + status-dialog wording, badges, error
   messages; vitest.
4. B1 e2e, manual docs, types diff (empty), PR with deliberate-expectation notes.
5. B2 migration + pgTAP + concurrency → app (helper, dialog, action, audit label)
   → types regen → vitest/e2e → docs → PR.

### A.5 New open questions (behaviour-changing)

- **N1. Does 「紐付けを外す」 on an approved 経費申請 keep the approval?**
  Recommended: **keep it** (reason + confirmation checkbox, audit
  `approval_preserved: true`). Adding links to an approved expense already keeps
  the approval (`PR5:1379-1394`, approval-preserved flow), removing them changes
  no amount or wallet, and a reset would temporarily drop the expense from the
  wallet balance. Alternative (the coordinator's example): return to 承認待ち and
  require re-approval, like a confirmed content change — stricter, but 会計 is
  the approver anyway, so it adds a round-trip without a second person.
- **N2. Unlinking when an item is 未執行.** Recommended: refuse (reopen the item
  first), because PR6 keeps those links for a later reopen. Alternative: allow,
  since the money already counts as 部費.
- **N3. Show the send-back reason to the applicant?** When 会計 moves an item back
  to 受付中, the reason is stored only in the audit log. Recommended: not in PR B
  (members are contacted directly); follow-up issue if needed.

### A.6 New risks

- **Classifier rewrite fragility:** the effective classifier exists only as the
  PR7-patched body; the anchored replace must fail closed if the anchor text is
  not found, and production must match local (both include PR7). Never restate
  from PR6a source.
- **Q2 widens 会計 Data API writes:** relaxing the PR6c guard for 申請額 before
  審査通過 must not touch the 領収書受領済 protection (PR6a review S2); the new
  pgTAP keeps the 審査通過/領収書受領済 refusals.
- **O6 relaxation** returns an item with live (even approved) purchases to an
  applicant-editable state; mitigated by the group lock, the FK on delete, and the
  unchanged consult from 審査通過 onward.
- **Unlink is a new write RPC** (security surface, provenance): owner+pending gate,
  own-items rule, frozen/consult checks, audit; refunded purchases stay on the
  admin correction path.
- **Wallet balance effect** if N1 = reset.
- Two migrations from one issue plus the parallel session's `20261215100000`:
  three timestamps must stay ordered on develop/staging.
