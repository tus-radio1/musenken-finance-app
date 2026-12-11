# Issue #85 — Cross-group approval queue on home + unified filter/search UI

Status: plan (investigation only, no code changed). Date: 2026-12-10.

Scope:
- **A**: show every pending request across 班 on the 会計 / admin home screen
  and allow approve/reject from that list. This follows owner comment 1.
- **B**: unify the filter and search UI on seven screens. Owner comment 2
  named six: 出納帳, 支援金管理, 経費申請, 支援金申請, 部員情報 and 部員管理.
  The coordinator's scope update added 変更履歴 (`/audit-logs`).

---

## 1. Current state (evidence)

### 1.1 What "pending approval" means today

| Kind | Table / column | "Waiting" status | Decision path | Who decides |
|------|----------------|------------------|---------------|-------------|
| Expense / income (ordinary) | `transactions.approval_status` (ENUM `approval_status`) | `pending` (受付中) | Server Action `updateTransactionStatus` `app/actions.ts:434-556` → conditional UPDATE `app/actions.ts:525-552` (`.eq("approval_status","pending")` plus creator/FY/wallet match; 0 rows → `STALE_TRANSACTION_ERROR`) | admin + 会計, never own row, 会計 current FY only (`lib/roles/permissions.ts:149-165` `checkTransactionApproval`) |
| Subsidy-linked purchase (`subsidy_item_links.role='purchase'`) | `transactions` + `subsidy_item_links` | `pending` | `LinkedDecisionDialog` → `decideLinkedPurchase` RPC action (`components/transaction/linked-decision-dialog.tsx:1-60`, `app/(authenticated)/subsidies/purchase-actions.ts`). `updateTransactionStatus` refuses these (`app/actions.ts:173-194`, `:479-480`) | admin + 会計, never own; needs `version` and full link snapshot |
| Subsidy grant transaction (`role='grant'`) | `transactions` + links | n/a | Grant operations only (`components/approval-actions.tsx:137-143`, `lib/roles/permissions.ts` `getTransactionRowPermissions` grant branch) | not approvable from a ledger row |
| Transfer (資金移動) | `transactions.transaction_kind='transfer'` | created `approved` (`20261025100000_auto_approve_transfers.sql`). Legacy pending legs may exist (`lib/status-display.ts:65`) | none: `checkTransactionApproval` returns `forbidden` for transfers (`permissions.ts:156`) | nobody |
| Subsidy application | `subsidy_items.status` (ENUM `subsidy_status`) | `pending` (受付中) → next is `accounting_received` (受付済). **There is no approve/reject decision at this step.** 却下 is allowed only from 受付済 (`docs/manual/business-flows/by-screen.md` 支援金管理, `flows.md:207-222`) | `set_subsidy_status` RPC with dry-run plus version (`app/(authenticated)/subsidies/manage/actions.ts:57` `updateSubsidyStatus`; UI `_components/status-change-dialog.tsx`, 284 lines, needs the full `SubsidyItem`) | admin + 会計 (会計 current FY only) |

Other transaction statuses (`accepted`, `receipt_received`, `refunded`,
`received`) are set only through the edit form. They are not part of the
approve/reject flow (`docs/manual/business-flows/flows.md:105-135`).

### 1.2 Existing approve/reject UI

- `components/approval-actions.tsx` (255 lines) is a self-contained client
  component. It renders:
  - the ✓ button, which opens a wallet-selection AlertDialog (`:160-253`);
  - the ✕ button, which opens `RejectDialog` (`:205-210`).

  It only needs `transactionId`, `status`, `canApprove`, `isMyTransaction`,
  `currentFinancialAccountId/Name`, `walletAccounts` and `walletLoadError`.
  After success it fires `window.dispatchEvent(new Event("ledger-refresh"))`
  (`:98`, `:128`). It does **not** call `router.refresh()`.
- `components/reject-dialog.tsx` was added in Issue #70. The reason is
  required, trimmed and at most 500 characters, validated by
  `lib/rejected-reason.ts`, which the Server Action also uses
  (`app/actions.ts:451-457`). It can be reused as-is. The only caveat is the
  hard-coded `id="reject-reason"` (`reject-dialog.tsx:76`). That is harmless
  because AlertDialog content mounts only while open, so only one dialog
  exists at a time.
- Linked purchases go through `LinkedDecisionDialog`. That dialog needs
  `version` and the `TransactionSubsidyLink` snapshot, which the ledger
  builds with `readGroupSubsidyLinks` and
  `readConfirmedPurchaseAllocationTotals` (`lib/ledger-data.ts:33-113`). These
  reads are expensive to reproduce across groups. The production flag
  `subsidy_linked_ledger_enabled` is `false` (`flows.md:450`), so such rows
  are rare.

### 1.3 Authorization layers

- App layer: `isAdminOrAccounting` (`lib/roles/permissions.ts:48-50`),
  `checkTransactionApproval` (`:149-165`) and `getTransactionRowPermissions`
  (`:336-372`).
- Server Action: tier-7 refusal, a fresh row read, link refusal and FY check
  (admin skips it), then `checkTransactionApproval`, an active-wallet check
  and a conditional write (`app/actions.ts:459-552`). It revalidates `/ledger`
  and `/applications` only (`:554-555`), not `/`.
- DB:
  - `guard_transaction_*` trigger (`supabase/migrations/20261024100000_guard_transaction_approval_and_filing.sql:93-118`):
    approval-field changes need a valid approver.
  - RLS SELECT (`supabase/migrations/20261204180000_enforce_read_visibility.sql:287-300`):
    `created_by = auth.uid() OR can_read_group(group)`.
    `can_read_group` returns true for every group when `is_officer_reader()`
    (admin, 会計, 部長, 副部長; `:31-66`).
  - Result: **admin and 会計 can already read pending rows of every group,
    including the club group, with a plain query.** No new RLS is needed.
- Index `idx_transactions_approval_status` already exists
  (`supabase/migrations/00000000000000_initial_schema.sql:166`).

### 1.4 Fiscal-year rules

- `fiscal_year_id` has been NOT NULL since Issue #66
  (`20261210140000_require_transaction_fiscal_year.sql`).
- 会計 may approve only current-FY rows; admin may approve any year
  (`app/actions.ts:484-498`, `permissions.ts:161-163`).
- The Issue #71 transfer rule (会計 current FY only) does not apply, because
  transfers are not approvable.
- The ledger marks past years read-only for non-admins
  (`app/(authenticated)/ledger/page.tsx:63-65`).

### 1.5 Home screen

- `app/(authenticated)/page.tsx:22-187` is one page for every role. Role
  comes from `getCurrentRoles()` (`lib/auth/context.ts:86`), loaded in
  parallel with the current FY, groups and wallets (`page.tsx:28-40`).
- The page shows `RecentApplications` (the caller's own latest 5) and
  `DashboardStats` (the caller's own counts), plus the mobile FAB.
- There is no role-specific content.
- Groups (`getAccountingGroups`) and wallets (`financial_accounts` with
  `is_active`) are already fetched. Both are needed by the queue and the
  approval dialog.

### 1.6 Filter/search UI per screen (B)

| # | Screen / route | Components | Current controls | URL params | Filtering | Sort UI |
|---|----------------|------------|------------------|-----------|-----------|---------|
| 1 | 出納帳 `/ledger` | `components/ledger-view.tsx` (477 lines; state `:131-138`, memo `:270`, bar `:407`), `components/ledger/ledger-filter-bar.tsx` (116) | Group `Select` (header), year (`FiscalYearSelector`), search `Input` "検索..." (no label), status `Select` "すべて", wallet `Select` "全財布" and kind `Select` "全種別" (club only), count "N件 / M件中" | `?year=` only. The group is not in the URL (`ledger-view.tsx:97-99`) | client, over all rows of the group and year | table header `SortableHeader` (`ledger-desktop-table.tsx:48`), tri-state |
| 2 | 支援金管理 `/subsidies/manage` | `client-page.tsx` (659; state `:109-115`, filter `:184-208`, bar `:578`), `_components/manage-filter-bar.tsx` (172) | Search "項目名で検索...", category `Tabs` (すべて/活動/連盟/特別), 期 `Select`, 申請者 `Combobox` (Issue #70), 状況 `Select`, sort buttons 申請日/申請額 inside the bar. Labels use `<span id>` plus `aria-labelledby`, on a `bg-muted/50` panel | `?year=` | client, all items of the year (`lib/subsidies-data.ts:9-36`, no pagination) | buttons in the bar |
| 3 | 経費申請 `/applications` | `page.tsx` (`PAGE_SIZE=50`, `:21-46`), `components/applications-table.tsx` (519; state `:97-102`, memo `:127-167`, bar `:178-225`) | Search "概要で検索..." (no label), 収支 `Select`, 会計区分 `Select`, 状態 `Select`, Filter icon. Count "x / y 件表示" at the bottom (`:515`) | `?page=` | **client, current 50-row page only** | table headers 日付/金額 |
| 4 | 支援金申請 `/subsidies` | `page.tsx` (`PAGE_SIZE=50`, `:18-56`), `components/subsidy-items-table.tsx` (state `:57-63`, memo `:111-150`), `components/subsidy/items-filter-bar.tsx` (111) | Search "概要で検索...", 種別, 収支, 会計区分 and 状態 `Select`s with a Filter icon (no labels) | `?page=` | **client, current 50-row page only** | table headers (`items-desktop-table.tsx:78,93`) |
| 5 | 部員情報 `/members` | `components/members-table.tsx` (356; state `:82-87`, filter `:135-169`, bar `:173-283`) | 氏名 and 学籍番号 search `Input`s (labelled), 学年 `Select`, 役職 multi-select `Popover`+`Checkbox`, 「現役部員のみ」 `Checkbox`, 「フィルタをクリア」. Count at the bottom (`:352`) | none | client, all members | table headers |
| 6 | 部員管理 `/members/manage` | `_components/manage-members-client.tsx` (675; state `:164-169`, filter `:269-305`, bar from `:307`) | **Near-verbatim copy of #5** (same states, same markup) | none | client | table headers |
| 7 | 変更履歴 `/audit-logs` | `page.tsx` (159; form `:87-118`), `_components/actor-filter.tsx` (Combobox plus hidden input), `lib/audit-log-display.ts:37` (`auditLogParamsSchema`) | Native `<select>` 対象 and 操作, 変更者 `Combobox`, 開始日/終了日 `Input type=date`, 「絞り込む」 submit and 「リセット」 link, inside a `rounded-lg border bg-card` grid | `table, action, actor, from, to, page` (zod-validated) | **server**, GET form, 50/page (`:49-58`) | none (changed_at desc) |

Shared building blocks:
- `components/ui/combobox.tsx`: Issue #70 member combobox with NFKC,
  case-insensitive filtering (`filterComboboxOptions`), tested in
  `tests/components/combobox.test.ts`.
- `lib/member-options.ts`: `buildMemberOptions`, with 会計 first.
- `lib/status-display.ts`: `getStatusOptions(domain)`.
- `components/fiscal-year-selector.tsx:43`:
  `router.push(\`${basePath}?year=${year}\`)` drops every other query param.
  This must be fixed once filters live in the URL.
- `docs/manual/project-status/ui-design.md:86` already lists unlabelled
  filter inputs (a11y debt). `refactoring.md` R10 flags the filter and sort
  logic inside oversized client components.
- No URL-state library (`nuqs`) is installed. The stack is Next 16.5 and
  React 19.3.

### 1.7 Doc drift noticed

The following statements in `docs/manual/business-flows/by-screen.md` predate
Issue #70 and are stale:
- 経費申請 (気づき): "承認画面で理由を入力する欄がありません".
- 出納帳 (気づき): "却下時に理由を入力できません".

`flows.md` ("理由は空") is also stale. Fix them in PR1's doc update.

---

## 2. Proposed design — A (approval queue on home)

### 2.1 Behaviour

- Visible only when `isAdminOrAccounting(access)`; tier-7 is already
  excluded inside that predicate. All other roles see today's home unchanged.
- A new card 「承認待ちの申請」 at the top of home, above
  `RecentApplications`. The header shows the total count; a zero state reads
  「承認待ちの申請はありません」.
- Rows: `transactions` with all of the following:
  - `approval_status='pending'`;
  - `deleted_at IS NULL`;
  - `transaction_kind <> 'transfer'`;
  - `created_by <> me`, because a viewer can never decide their own rows and
    the other approver will see them;
  - every fiscal year for admin; for 会計, see Q2.
- Columns: 班 (group name), 申請者, 日付 (`date`), 概要, 金額,
  申請日 (`created_at`), 年度 (only when rows span years), and 操作.
- Sort: client-side over 班, 申請者, 金額 and 申請日 (default oldest
  申請日 first, so stale requests surface). Uses the same tri-state
  `SortableHeader` pattern as the ledger. Mobile: card list plus a sort
  `Select` (the ledger and applications already split desktop table and
  mobile cards).
- Filter: 班 `Select` and 申請者 `Combobox`, through the PR2 common filter bar
  if PR2 lands first, otherwise added in PR2.
- Actions:
  - Ordinary rows: reuse `ApprovalActions` unchanged. Pass
    `canApprove = canApproveTransaction(access, row, profileId, isCurrentFY(row))`,
    `isMyTransaction=false` and `walletAccounts` from the home wallet query.
    The reject path therefore reuses `RejectDialog` and the Issue #70 rule
    with no new code.
  - Rows linked to a subsidy (`subsidy_item_links` purchase or grant): show
    the status badge plus a link 「出納帳で処理」. Rationale: their dialog
    needs a version and link snapshot that only the ledger loader builds, and
    the production flag is off.
  - 会計 viewing a past-FY row (only when Q2 = all years): a disabled-state
    hint 「過年度のため管理者のみ」.
- Refresh: the queue client component listens for `ledger-refresh` and calls
  `router.refresh()`. `ApprovalActions` already fires that event, so it needs
  no change. Also add `revalidatePath("/")` to `updateTransactionStatus`
  after `app/actions.ts:554`; this is a one-line change and harmless.
- Deep link: 班 cell → `/ledger?group=<id>&year=<fy>`. This needs the
  `?group=` support planned in B; until then, link to `/ledger`.

### 2.2 Data loading (no migration)

New `lib/approval-queue-data.ts` (`server-only`):
1. `transactions` select
   `id, version, date, created_at, amount, description, accounting_group_id, fiscal_year_id, created_by, approval_status, financial_account_id, transaction_kind`
   with `.eq("approval_status","pending").is("deleted_at",null).neq("transaction_kind","transfer").neq("created_by", profileId)`,
   `.order("created_at",{ascending:true})`, `.limit(QUEUE_LIMIT=200)` and
   `count: "exact"`. If count exceeds the limit, show
   「他 N 件は出納帳で確認してください」.
2. `subsidy_item_links` select `transaction_id, role`
   `.in("transaction_id", ids).in("role",["purchase","grant"])` to mark
   linked rows. Fail closed: on error, render every row without inline
   actions and show an error note.
3. `profiles` select `id, name` `.in("id", creatorIds)`, with the
   `getAccountingUserIdSync()` → 「会計」 override, as in
   `lib/ledger-data.ts:302-322`.
4. Group names and types from the already-loaded `getAccountingGroups`.
   Wallets from the existing home wallet query (it already selects
   `is_active`). The current FY is already loaded.

Pure helpers in `lib/approval-queue.ts`: row mapping, sort comparator and
per-row permission (wrapping `getTransactionRowPermissions` with
`isReadOnly=false`). These are unit-testable without Supabase.

Performance: pending rows are typically tens. The query is index-backed and
runs in parallel with the existing home queries. It runs only for
admin/会計. **A DB view or RPC is not needed.**

### 2.3 Subsidy 受付中 items (see Q1)

`subsidy_items.status='pending'` is not an approve/reject decision; the
next step is 受付済. Recommended: list a count plus the newest items in a
second small section 「受付待ちの支援金申請」 with a link to
`/subsidies/manage?status=pending`. That link depends on PR2 URL params;
until then, `/subsidies/manage`. Inline 受付 would mean moving
`StatusChangeDialog` (dry-run plus version flow, needs the full `SubsidyItem`)
out of `subsidies/manage/_components`. That is a larger, riskier change, so
it is deferred.

### 2.4 Files (PR1)

- `app/(authenticated)/page.tsx`: branch on `isAdminOrAccounting`, load the
  queue in parallel, render `<ApprovalQueue>`.
- New: `lib/approval-queue-data.ts`, `lib/approval-queue.ts`,
  `components/approval-queue/approval-queue.tsx` (client: sort state,
  refresh listener, desktop table plus mobile cards), and optionally
  `approval-queue-subsidy-summary.tsx`.
- `app/actions.ts`: add `revalidatePath("/")` (one line).
- Docs: `docs/manual/business-flows/by-screen.md` (home and ledger sections
  plus the stale 気づき), `by-role.md` (会計/admin), and `flows.md` (stale
  「理由は空」 and the 気づき line about the missing cross-group list).

---

## 3. Proposed design — B (unified filter/search UI)

### 3.1 Common building blocks (`components/filters/`)

| Piece | Purpose |
|-------|---------|
| `FilterBar` | One layout. Container `rounded-lg border bg-card p-3 sm:p-4`. Row 1: optional search field (full width on mobile). Row 2: `flex flex-wrap items-end gap-3` of fields. Trailing area: result count 「N件 / M件中」 and 「条件をクリア」 (shown only when any filter is active). |
| `FilterField` | Wrapper: visible `Label` with `htmlFor`/`id` (fixes the ui-design.md a11y item), consistent widths (`sm:w-40` default). |
| `SearchFilter` | `Input` with a `Search` icon, labelled, debounced (300 ms) when URL-backed. |
| `SelectFilter` | Radix `Select` with a leading 「すべて」 option (value `all`), options from a typed list (`getStatusOptions`, group list, etc.). |
| `ComboboxFilter` | Wraps the Issue #70 `Combobox` with 「すべて」 first; members via `buildMemberOptions`. Replaces `ActorFilter` and the manage applicant combobox. |
| `MultiSelectFilter` | Popover plus checkbox list (moved from the members screens). |
| `CheckboxFilter`, `DateRangeFilter` | 現役部員のみ; 開始日/終了日 (audit logs). |
| `SortableHeader` | Promoted from `components/ledger/ledger-desktop-table.tsx:48`. Mobile uses a 「並び替え」 `SelectFilter`. The sort buttons inside the 支援金管理 bar are removed. |
| `useFilterParams(schema)` | Hook: reads `useSearchParams()`, parses with a per-screen zod schema (defaults on invalid values, like `auditLogParamsSchema`), and writes with `router.replace(?…, { scroll: false })`. It removes default values from the URL and resets `page` when a filter changes. |

Conventions:
- Labels: 検索, 会計グループ, 状態, 申請者, 期間 and so on. Placeholders
  name the searched field (「概要で検索」, 「項目名で検索」,
  「名前・学籍番号で検索」).
- 「すべて」 is always the first option. Status option lists always come from
  `lib/status-display.ts`.
- Category `Tabs` become a `Select`.
- URL keys: `q`, `status`, `group`, `applicant`, `kind`, `wallet`,
  `income`, `category`, `term`, `grade`, `roles` (comma list), `active=1`,
  `sort`, `dir`, plus the existing `year`, `page`, and the audit keys
  `table`, `action`, `actor`, `from`, `to`. Audit keys stay unchanged, so
  bookmarks keep working.
- `FiscalYearSelector` changes to merge into the current search params
  (drop `page`) instead of `?year=` only.

### 3.2 Per-screen migration

| Order | Screen | Change | Risk |
|-------|--------|--------|------|
| 1 | 部員情報 + 部員管理 | Extract the shared `MemberFilters` and filter/sort logic (`lib/member-filters.ts`). This removes the duplicate code in `members-table.tsx` and `manage-members-client.tsx` (R10), then renders it with `FilterBar`. | low; establishes the components |
| 2 | 支援金申請 + 経費申請 | Replace `ItemsFilterBar` and the inline bar in `applications-table.tsx` with `FilterBar`. If Q4 = server-side: move filters into the page query (`.eq`/`.ilike` with `%`/`_` escaped, `count: exact`). | medium (Q4) |
| 3 | 支援金管理 | Replace `ManageFilterBar`; Tabs become a Select; sort moves to headers; URL params so that A can link to `?status=pending`. | medium; large client file |
| 4 | 出納帳 | Replace `LedgerFilterBar`; add `?group=` (initial group from the URL in `ledger/page.tsx`, validated against `displayTeams`, plus `router.replace` on change); keep the Realtime behaviour. | medium–high; most-used screen and heaviest E2E coverage |
| 5 | 変更履歴 | Keep server-side filtering and the GET form (works without JS). Rebuild the markup with `FilterBar`, `FilterField`, `SelectFilter` and `ComboboxFilter`, replacing the native `<select>` (hidden inputs for Radix values, as `ActorFilter` does today). Apply mode depends on Q3. | low |
| 6 | Approval queue (A) | Adopt `FilterBar` (班, 申請者). | low |

---

## 4. PR split recommendation

1. **PR1 — A: approval queue on home** (`feat/issue-85-approval-queue`).
   It is independent of B, delivers the issue's "done when" condition, and
   needs no migration. It links to `/ledger` and `/subsidies/manage` without
   params for now.
2. **PR2 — B foundation + members + audit logs**: `components/filters/*`,
   `useFilterParams`, the `FiscalYearSelector` merge fix, and screens 1 and
   5 above. These have the smallest blast radius and prove the components.
3. **PR3 — B transaction and subsidy screens**: 経費申請, 支援金申請,
   支援金管理, 出納帳 (`?group=`), and the queue adopting `FilterBar` plus
   deep links (`?group=`, `?status=pending`).

If the reviewer prefers smaller diffs, PR3 can split into 3a (経費申請 and
支援金申請) and 3b (支援金管理 and 出納帳). Each PR updates
`docs/manual/business-flows/by-screen.md` for the screens it touches.

---

## 5. Test plan

### PR1
- vitest, `tests/lib/approval-queue.test.ts`:
  - mapping;
  - sort by 班, 申請者, 金額 and 申請日, ascending and descending, with ties;
  - per-row permission: 会計 past FY → no approve; linked → no inline action;
    transfer excluded; own row excluded.
- vitest, `tests/lib/approval-queue-data.test.ts` with `tests/helpers/supabase-mock.ts`:
  - query filters (`pending`, `deleted_at`, `transfer`, `created_by`, limit,
    count);
  - fail-closed handling of link and profile errors;
  - the 会計 name override.
- vitest: if the action gains `revalidatePath("/")`, extend
  `tests/actions/transaction-actions.test.ts`.
- pgTAP: none (no DB change). Optionally add one assertion to
  `transaction_write_permissions.test.sql` that 会計 can SELECT pending rows
  of a team group it has no role in. This documents the RLS assumption the
  queue relies on.
- Playwright, new `e2e/approval-queue.spec.ts`. Scope locators to the
  「承認待ちの申請」 region, because the shared E2E DB holds other tests'
  pending rows; filter by `uniqueDescription`.
  1. Seed pending rows in `groups.team` and `groups.open` from memberA via
     `seedExpense`. As `accounting`, home shows both rows.
  2. Approve one row (wallet dialog). It disappears and the ledger shows
     承認済.
  3. Reject the other with a reason. It disappears and the reason is
     stored. Assert that an empty reason keeps the button disabled.
  4. `memberA` / `president` / `general` home has no queue region.
  5. Admin's own pending row is absent from the admin queue but present for
     `accounting`.
  6. Sorting by 金額 reorders rows (two seeded rows).
  7. Add a mobile-viewport check to `responsive.spec.ts`.

### PR2 / PR3
- vitest:
  - `useFilterParams` (parse defaults, invalid values, removal of defaults,
    `page` reset);
  - each screen's pure filter/sort function (`lib/member-filters.ts`, plus
    extracted ledger, applications and subsidy predicates);
  - `FiscalYearSelector` param merge;
  - `tests/pages/audit-logs.test.ts` updated for the new markup.
- If Q4 = server-side: page-query tests for `.ilike` escaping and
  `count: exact`.
- Playwright:
  - per screen, filter → URL contains the params → reload keeps the filter →
    「条件をクリア」 resets;
  - ledger `?group=` deep link opens the right group;
  - re-run the existing `transaction-wallets`, `subsidy-*`, `transfer-*` and
    `permissions` specs. `openLedger` uses the 「会計グループ」 combobox name,
    which must be preserved.
- pgTAP: none.

---

## 6. Risks

- **Stale decisions**: a row may be decided in another tab or by the other
  approver. This is already covered by the conditional UPDATE
  (`STALE_TRANSACTION_ERROR`). The UI must refresh after an error as well
  (listen to `ledger-refresh` and also call `router.refresh()` on error).
- **Self-approval exposure**: own rows are filtered out in the query, and
  the action rechecks `own_transaction`. A filtering bug cannot cause a
  self-approval.
- **Linked purchases**: inline approval would bypass the link-aware RPC. It
  is prevented by design (link-out), and the action also refuses
  (`app/actions.ts:479`). The link read fails closed.
- **Home latency for approvers**: three extra small queries, parallelised.
  Other roles are unaffected.
- **B regressions**: the ledger and 支援金管理 are large client components
  with many E2E specs that depend on labels and combobox names. Keep
  accessible names stable or update the specs in the same PR.
- **URL-backed filters plus Realtime**: `router.replace` must not remount
  `LedgerView`. Use the `scroll:false` replace and keep the selected group
  in sync, not as a key.
- **Server-side search (Q4)**: user text in `.ilike` must escape `%`, `_`
  and `\`. Never build `.or()` strings from raw input (PostgREST filter
  injection).
- **Doc drift**: several 気づき entries are stale (section 1.7). Leaving
  them misleads future investigations.

---

## 7. Open questions for the user

**Q1. Include subsidy applications in the queue?**
Subsidy 受付中 is a "receive" step, not approve/reject.
- (a) Expense transactions only.
- (b) Transactions with inline approve/reject, plus a small 「受付待ちの支援金申請」
  section that links to 支援金管理. *(recommended)*
- (c) Inline 受付 for subsidies too, by moving `StatusChangeDialog` into a
  shared location. This adds about one PR of work.

**Q2. Fiscal-year scope for 会計?**
- (a) Current FY only for 会計, all years for admin. Past-year rows are
  hidden from 会計. *(recommended: matches what 会計 can act on)*
- (b) All years for both, with past-year rows shown disabled for 会計.

**Q3. Filter apply mode in B.**
- (a) Instant apply everywhere, with search debounced. 変更履歴 switches to
  instant too.
- (b) Instant on the client-filtered screens; 変更履歴 keeps the explicit
  「絞り込む」 button in the same visual layout. *(recommended: server
  pagination, works without JS)*

**Q4. Paginated screens (経費申請, 支援金申請) filter only the visible 50 rows.**
Fix this in B?
- (a) Keep client filtering; UI unification only.
- (b) Move their filters and sort to the server query via the new URL
  params. *(recommended: same URL contract; fixes a documented defect)*
- (c) Drop pagination and load all of the caller's rows.

**Q5. Persist filters in the URL (shareable, survives reload)?**
- (a) Yes, on all seven screens, including `?group=` on the ledger.
  *(recommended; also enables the queue's deep links)*
- (b) No, visual unification only, with component state kept local.

Defaults assumed if unanswered: Q1 (b), Q2 (a), Q3 (b), Q4 (b), Q5 (a).
Also assumed, not asked:
- 申請日 = `created_at`;
- the queue's default order is oldest first;
- the queue caps at 200 rows with an overflow note;
- the queue's own rows are excluded per viewer.

## Migration needed?

No. Admin/会計 cross-group SELECT is already allowed by RLS
(`can_read_group` → `is_officer_reader`). An approval-status index exists.
Approve and reject reuse `updateTransactionStatus`. B is UI-only; if Q4 is
(b), it uses plain PostgREST filters.

## 8. User decisions (2026-12-10)

- Q1 = (b): inline approve/reject for expense transactions only; a small 「受付待ちの支援金申請」 section with count + link to 支援金管理.
- Q2 = (a): 会計 sees current fiscal year only; admin sees all years.
- Q3 = (b) (assumed default, not asked): instant apply everywhere except `/audit-logs`, which keeps its 「絞り込む」 button.
- Q4 = (b): move filters/sorting of `/applications` and `/subsidies` into the server query (fixes the 50-row defect).
- Q5 = (a): filter state in URL on all 7 screens, including `?group=` on `/ledger`.
- PR split: PR1 = A (home queue, no migration), PR2 = B foundation + `/members`, `/members/manage`, `/audit-logs`, PR3 = B for `/applications`, `/subsidies`, `/subsidies/manage`, `/ledger`.

## 9. Notes for PR3 from the PR2 review (2026-12-10)

- Server-filtered screens use `useFilterParams(..., { mode: "router" })`. The stale-base fix and `isPending` land in PR2.
- `app/(authenticated)/loading.tsx` may replace the whole page, including the filter bar, on a searchParams-only `router.replace`, so the search input would lose focus or text. Verify this on a server-filtered screen. If it happens, keep `FilterBar` outside the suspending subtree, or wrap the data fetch in its own `<Suspense key=…>`.
- A schema whose default is not empty needs an explicit "all" sentinel (an "all" choice is serialized as empty and removed from the URL).
- `/ledger?group=` must be validated server-side against the visible teams. `FiscalYearSelector` now keeps other params, so a group that is invalid in a past year must fall back cleanly.
- The home queue's 「出納帳で処理」 link, overflow link and 班 cell should deep-link to `/ledger?group=…&year=…` once that exists.
- Pre-existing (found in the PR1 E2E diagnosis): `/applications` orders by `date` only (`app/(authenticated)/applications/page.tsx:45`), so rows on the same date page unpredictably. PR3 moves this screen's filtering to the server, so add a `created_at desc` tie-break there.
