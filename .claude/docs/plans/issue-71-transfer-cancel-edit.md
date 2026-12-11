# Issue #71: edit and delete a fund transfer (資金移動) from the ledger

Status: investigation + design proposal (2026-12-10). Nothing implemented.
Owner requirements (issue comment, binding):

1. Transfer applicant and approver default to 「会計」; the approval status shows 「処理済」.
2. Transfers get the same three-dot (kebab) menu at the right edge as other rows, so they can be edited.

Issue done-criteria: accounting can cancel both legs together, single-leg operations stay
impossible, the cancellation is audit-logged, covered by pgTAP and E2E.

Note: the line numbers cited in the issue body (`permissions.ts:133,159,191,293`) are
stale; current locations are given below.

---

## 1. Current state (evidence)

### 1.1 Data model of a transfer

- `transactions` gained `financial_account_id`, `transaction_kind`, `transfer_id`:
  `supabase/migrations/20260612120000_add_club_wide_ledger.sql:61` (transfer_id), `:101`
  (kind CHECK `income|expense|transfer`), `:110-111` (index on transfer_id).
- `approval_status` is the enum `public.approval_status`
  (`supabase/migrations/00000000000000_initial_schema.sql:16,143`). `created_by` and
  `approved_by` are FKs to `profiles(id)` (`initial_schema.sql:145-146`).
- `fiscal_year_id` is NOT NULL since Issue #66
  (`supabase/migrations/20261210140000_require_transaction_fiscal_year.sql:112-113`).
- `version` is bumped by the database on every real change and cannot be written by
  clients (`supabase/migrations/20261208140000_subsidy_pr5_purchase_rpcs.sql:60-93`,
  trigger `zz_transactions_version`). It can serve as an optimistic-concurrency token.
- A transfer is two rows with the same `transfer_id`, kind `transfer`, in the club
  group (`type = 'club'`), opposite amounts, same date / fiscal year / description /
  remarks / receipt_url (`20261210140000_require_transaction_fiscal_year.sql:72-84`).

### 1.2 Creation path

- Live definition of `public.create_transfer(date,integer,uuid,uuid,text,text,text,uuid)`:
  `20261210140000_require_transaction_fiscal_year.sql:14-95`. SECURITY DEFINER,
  `search_path = ''`; password-change and Tier 7 guards (`:36-44`); accounting/admin only
  when called with a JWT (`:46-48`); `from <> to`, `amount > 0` (`:49-54`); fiscal year from
  the date, 22023 when none (`:64-70`); inserts both legs `approved`, with
  `created_by = approved_by = COALESCE(auth.uid(), p_created_by)` (`:33`, `:79`, `:83`).
- Gaps in `create_transfer`: no active-wallet check (the write guard is bypassed because
  the function runs as its owner, see 1.6), and no current-fiscal-year limit for
  non-admin accountants. A UI-only limit exists: the 資金移動 button is hidden on a
  read-only (past-year) ledger (`components/ledger-view.tsx:148-149,344-346`), but the
  date picker can still pick a past-year date.
- Transfers created before `20261025100000_auto_approve_transfers.sql` were inserted
  `pending` (`20260612120000_add_club_wide_ledger.sql:296-316`) and no UI path can ever
  approve them (`lib/roles/permissions.ts:156`). Production may therefore hold stuck
  `pending` transfer legs that wallet balances exclude. This has not been verified.
- Server Action `createTransfer`: `app/(authenticated)/ledger/actions.ts:71-121`.
  Accounting/admin check via `canCreateClubTransaction` (`:92`), passes
  `p_created_by: auth.profileId` (`:107`), maps the no-FY message (`:113-115`).
- `TransferForm` (`components/transfer-form.tsx`) is create-only, uncontrolled, and has
  no receipt upload UI. `receipt_url` is passed through but never set by the form
  (`:99`). Schemas: `lib/schema.ts:64-85` (form), `lib/validations.ts:212-224` (action).

### 1.3 Single-leg operations are blocked (app level only)

- `checkTransactionApproval` denies transfers: `lib/roles/permissions.ts:156`.
- `canEditTransaction` denies transfers: `permissions.ts:184`.
- `canDeleteTransaction` denies transfers: `permissions.ts:218`.
- `getTransactionRowPermissions` returns no permissions for transfers:
  `permissions.ts:346-348`.
- Linked-purchase helpers also exclude transfers (`permissions.ts:378,394`).
- `updateTransaction` / `deleteTransaction` rely on these predicates
  (`app/actions.ts:622-629`, `app/actions.ts:941-943`). The header comment says
  "Transfers are approved by create_transfer; individual legs cannot be changed"
  (`app/actions.ts:21`).
- **The database does NOT block it.** The DELETE policy allows any accounting/admin
  delete (`supabase/migrations/20261023100000_grant_accounting_group_and_delete_rights.sql:17-20`).
  `guard_transactions_write` is `BEFORE INSERT OR UPDATE` only
  (`20261022120000_guard_protected_write_columns.sql:186-189`), and its transfer checks
  apply only to restricted writers, which excludes admin and 会計
  (`20261022120000_guard_protected_write_columns.sql:54-55`,
  `20261206140000_issue94_wallet_selection.sql:209-235`). An accountant with a JWT can
  therefore `DELETE`/`UPDATE` a single transfer leg directly through PostgREST and leave
  a half transfer.
- Subsidy links can never attach to a transfer
  (`20261208100000_subsidy_pr4_link_foundation.sql:594-597`). The link constraint
  trigger only fires on amount/kind/group/transfer_id changes and passes when there are
  no links (`:745-753`). Issue #90 subsidy links are therefore not a concern for
  transfers.

### 1.4 Ledger display today

- The data read selects `created_by, approved_by, transfer_id, version`
  (`lib/ledger-data.ts:178`). Names come from a profile map in which the accounting
  system user id is statically named 「会計」 (`lib/ledger-data.ts:308-322`). That id
  comes from `getAccountingUserIdSync()`, i.e. the env var or the hardcoded fallback,
  not the DB `system_config`. The name map feeds `created_by_name` and
  `approved_by_name` (`lib/ledger-data.ts:331-336`).
- Desktop table: the 「移動」 badge (`components/ledger/ledger-desktop-table.tsx:207-214`).
  The status column renders `ApprovalActions`, which shows `StatusBadge` 「承認済」 for
  approved rows (`:318-332`; `components/approval-actions.tsx` non-pending branch). The
  approver column is at `:336`. Row actions render `TransactionRowActions` (`:338-353`)
  with flags from `getTransactionRowPermissions` (`:185-190`).
- Mobile cards follow the same pattern (`components/ledger/ledger-mobile-cards.tsx:91,110,139,212,255`).
- Status labels: `approved` = 「承認済」, `refunded` = 「処理済(確定)」
  (`lib/status-display.ts:22-26,37-41`). No plain 「処理済」 label exists.
- So today a transfer leg shows applicant = the real accountant's name, status 「承認済」,
  approver = the same accountant, and no kebab menu. The E2E test pins exactly this
  behaviour (`e2e/transfer-audit-logs.spec.ts:30-49`).
- Side effect of today's attribution: `created_by = accountant` makes both legs appear
  in that accountant's personal 経費申請 list and dashboard
  (`app/(authenticated)/applications/page.tsx:45`, `app/(authenticated)/page.tsx:69`).

### 1.5 What 「会計」 is in the data model

There are two distinct concepts:

- **Role 「会計」**: `roles.name = '会計'`, checked by `has_role('会計')` and
  `is_accounting_or_admin()`
  (`20261023100000_grant_accounting_group_and_delete_rights.sql:7-15`;
  `lib/roles/permissions.ts:7-10`).
- **Shared accounting system user**: a profile whose id is stored in
  `system_config.accounting_user_id` (seeded `9701edd2-bd9d-4d57-9dd6-7235686103bf` by
  `supabase/migrations/20260320100300_add_system_config.sql`), with name 「会計」, an auth
  user that cannot sign in, and the 会計 role (`supabase/seed.sql:51-110`). The app reads
  it through `getAccountingUserId()`, which tries DB, then env, then fallback
  (`lib/system-config.ts:14-39`; fallback constant in `lib/system-config.shared.ts`). The
  member pickers put it first under the label 「会計」 (`lib/member-options.ts:63-84`).
  Admins can assign it as applicant/approver on ordinary rows
  (`app/actions.ts:90-108,720-735`).
- `.claude/STATE.md:197` records "prod `system_config` is empty". In production the id
  therefore probably resolves through the env var or the hardcoded fallback. Whether a
  profile with that id exists in production has not been verified. A DB-side
  `created_by = <accounting user>` needs that profile to exist (FK).
- The owner's 「会計」 is therefore best read as **this shared accounting system user**,
  which the app already uses as the "applicant/approver = 会計" value elsewhere.

### 1.6 Audit-log mechanism

- One generic row trigger, `private.audit_row_change()`, runs AFTER INSERT/UPDATE/DELETE
  on `transactions` (attachment: `20261204140000_trusted_audit_row_triggers.sql:325-327`;
  latest function body with `actor_label`:
  `20261204150000_expand_trusted_audit_coverage.sql:14-178`). It stores full old/new
  row snapshots, `changed_by = auth.uid()` and `actor_kind = 'user'` for JWT calls,
  including inside SECURITY DEFINER RPCs. It skips no-op updates. API roles cannot
  write `audit_logs` (`20261204140000...:8-10`).
- An RPC that updates or deletes both legs therefore produces two
  `UPDATE`/`DELETE` audit rows attributed to the real actor, with no extra code. The
  `transfer_id` inside the snapshots links them. Some RPCs add an extra `db_rpc` row
  with an `operation_id` (for example `20261208120000_subsidy_pr2_status_rpc.sql:391-421`);
  this is optional here.
- A migration-time data backfill runs as `postgres` without a JWT, so its audit rows get
  `actor_kind = 'unknown'`. The only `system` label is hardwired to the fiscal-year
  rollover (`20261204150000...:80-90`).

### 1.7 Fiscal-year locks

- Ledger read-only flag: `!isCurrentFY && !isGlobalAdmin`
  (`app/(authenticated)/ledger/page.tsx:65`). A read-only ledger hides every row action
  (`permissions.ts:346`).
- The DB enforces the past-year rule only for some operations: approval-field changes
  via the guard (`20261206140000...:102-130`, app side `permissions.ts:195-204`), and
  wallet correction, which accounting may make only when both the stored and the new
  fiscal year are current (`20261206140000...:165-187`; `permissions.ts:294-305`).
  `delete_group_year_data` allows accounting only in the current year and admins in any
  year (`20261208100000...:843-897`). Plain DELETE has no DB fiscal-year check.
- Established policy (D7): accounting works on the current fiscal year only; admins may
  correct any year.

### 1.8 Three-dot menu component

- `components/transaction-row-actions.tsx`: renders nothing when `!canEdit && !canDelete`
  (`:121`). The trigger is a ghost button with sr-only 「メニューを開く」 (`:124-130`).
  Items are 編集, which opens `TransactionForm` (`:132-137,172-188`), and 削除, which
  opens an AlertDialog (`:138-170`). Delete calls `deleteTransaction(id)`, a **physical
  delete** (`app/actions.ts:945-960`); the audit trigger keeps the full row snapshot.
- The menu cannot serve transfers as-is: it is single-row and tied to `TransactionForm`
  (income/expense type, group, people, status fields).

### 1.9 Aggregations that see transfers

- `get_wallet_balances`: counts non-deleted rows with status accepted / approved /
  receipt_received / refunded / received, transfers included
  (`20261210120000_issue67_wallet_balances.sql:55-68`).
- Club summary: transfers are excluded from income/expense. `transferTotal` sums the
  positive legs that are neither pending nor rejected (`lib/ledger.ts:256-282`).
- `get_budget_usage` excludes transfers
  (`20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:57`).
- A physical delete or an in-place update of both legs keeps every one of these
  correct with no code change.

### 1.10 Existing tests touching transfers

- pgTAP `supabase/tests/database/transfers.test.sql`: asserts
  `created_by = approved_by = the JWT actor` (`:41-48`, `:89-96`), audit INSERT ×2
  (`:49-51`), audit failure atomicity (`:53-83`), role rejections and validation
  (`:98-107`), anon has no execute grant (`:111-113`).
- pgTAP `transaction_db_guards.test.sql:400-410` asserts
  `created_by = auth.uid()` on transfers. `temp_password_gate.test.sql:234-235` and
  `read_visibility.test.sql:178` cover the guards. `definer_search_path.test.sql:101-115`
  keeps a registry of authenticated mutation RPCs that must be postgres-owned SECURITY
  DEFINER functions.
- The Tier 7 guard injection list in
  `20261204180000_enforce_read_visibility.sql:513-527` applies only to functions that
  existed at that time. New RPCs must contain the guards themselves.
- Vitest: `tests/lib/roles-permissions.test.ts:451-465` ("prevents individual transfer
  operations"), `tests/actions/club-ledger-actions.test.ts:64-100`,
  `tests/lib/transfer-validation.test.ts`, `tests/lib/club-ledger.test.ts`.
- E2E: `e2e/transfer-audit-logs.spec.ts`. It asserts 「承認済」, no menu,
  `approved_by = accounting member` (`:33-48`), the audit viewer filtered by the real
  actor (`:51-66`), and that 部長 sees no transfer button (`:73-80`).

---

## 2. Interpretation of owner comment item 1

"申請者と承認者はデフォルトで『会計』, 承認状況も『処理済』" splits into two parts.

### 2a. Applicant / approver

| Option | What changes | Pros | Cons |
|---|---|---|---|
| **P1 (recommended)** Store the accounting system user in `created_by` and `approved_by` for new transfers and backfill existing transfer legs | `create_transfer` resolves the id in SQL; one-time UPDATE of existing legs | Data matches display. Sort and filter by name work. Transfers leave the accountant's personal 経費申請 list and dashboard (1.4). "default" stays meaningful if admins can later reassign. The real actor remains in `audit_logs.changed_by` (INSERT rows) | Needs the profile to exist in prod (FK). The backfill rewrites prod rows; the audit trail shows them as `actor_kind = 'unknown'` updates. Existing pgTAP/E2E assertions change (a requirement change, not weakening) |
| P2 Store for new transfers only, no backfill; display-override legacy legs as 「会計」 | `create_transfer` change + UI override | No prod data rewrite | Two representations coexist; the override logic stays forever |
| P3 Display-only: keep the real actor, render 「会計」 for transfer rows | UI only | No migration for this part | Display contradicts data. Personal lists still show transfers. Does not fit "default", which implies a stored, changeable value |

Resolution of "会計" in SQL: a new helper, `private.accounting_system_user_id()`. It
reads `system_config.accounting_user_id` and falls back to the same constant as
`ACCOUNTING_USER_ID_FALLBACK`, then requires `profiles.id` to exist (P0002 otherwise).
Production precondition (read-only check, see 7): the profile exists, and the Vercel
env `ACCOUNTING_SYSTEM_USER_ID` (when set) equals the id the DB resolves to. Otherwise
the ledger name map (`lib/ledger-data.ts:308`) shows a different label.

Legacy `pending` transfer legs (1.2): under P1 they also need a decision. Either set
them to `approved` (wallet balances change by the stuck amounts) or leave them
`pending` and let accounting delete or re-create them through the new menu. This is
user-owned; see Q1b.

### 2b. Status 「処理済」

- **S1 (recommended, treated as decided)**: keep `approval_status = 'approved'` in the
  DB and show the label 「処理済」 for `transaction_kind = 'transfer'` rows only. A new
  `TRANSFER_STATUS_DISPLAY` in `lib/status-display.ts` with a description such as
  「資金移動は登録時点で会計が処理済みです」 is used by a `transactionKind`-aware badge
  in the desktop table and the mobile cards. Zero aggregation impact.
- Rejected: storing `refunded` (labelled 「処理済(確定)」, carries subsidy-purchase
  semantics: `permissions.ts:380-395`). Also rejected: a new enum value, which would
  touch the enum, wallet balances, summaries, filters and status guards for a display
  change.

---

## 3. Delete / cancel design

| | (A) Physical delete of both legs via RPC | (B) Reversal rows | (C) Soft delete (`deleted_at`) of both legs |
|---|---|---|---|
| Consistency with existing ledger delete | Same as `deleteTransaction` (physical, `app/actions.ts:945-960`) | New concept | `transactions.deleted_at` exists, and ledger/balances filter it (`lib/ledger-data.ts:181`, `20261210120000...:61`). No transaction write path uses it today, and SELECT RLS hides deleted rows |
| Balances / summaries | Correct automatically | Wallet balances net out. `transferTotal` (`lib/ledger.ts:271-279`) double-counts unless changed. The ledger shows 4 rows per cancelled transfer | Correct automatically |
| Audit traceability | Two `DELETE` audit rows with full snapshots, real actor (1.6) | Four INSERT rows plus a new link column (`reverses_transfer_id`) | Two `SOFT_DELETE` audit rows; rows remain restorable by SQL |
| Fiscal-year locks | RPC enforces them | Reversal dated today crosses years: which year does it belong to? | RPC enforces them |
| Subsidy links / receipts | N/A (transfers cannot be linked; the form never sets receipts; storage objects are retained on delete per `20261025121000...` comment) | N/A | N/A |
| Edit story | Edit = in-place atomic update (section 4) | Edit = reverse + re-create, noisy | Same as A |
| Effort | Small | Large | Small, but a new pattern |

**Recommendation: (A)**, exposed in the kebab menu as 「削除」 (the owner asked for the
same menu as other rows, and ordinary rows say 削除). The audit trail already preserves
both legs in full, and every aggregation stays correct. Reversal rows are what a
bookkeeping system needs when periods are closed, but here past years are already
protected by the D7 lock (accounting cannot touch them; admin corrections are audited).

---

## 4. Edit design (three-dot menu)

Recommendation: an **atomic in-place update of both legs through a new RPC**, not
cancel-and-recreate. It keeps the row ids and `transfer_id`, so audit history stays
continuous (old/new snapshots per leg). Cancel-and-recreate would produce
DELETE + INSERT with new ids and break the history chain.

Editable fields: date, amount, from-wallet, to-wallet, description (摘要), remarks.
Not editable:
- accounting group (always club);
- kind;
- applicant, approver and status (fixed: 会計 / 会計 / 処理済);
- receipt (no receipt UI for transfers);
- fiscal year (derived from the date, as everywhere else).

Constraints the RPC enforces:
- caller is accounting or admin, not Tier 7, with no pending password change;
- exactly two live legs with that `transfer_id`, both kind `transfer`, one negative and
  one positive with equal absolute value, same date / fiscal year / club group.
  Anything else raises `transfer_inconsistent` and needs a manual fix;
- optimistic concurrency: the expected `version` of both legs must match, else 55000
  (the repo convention: conflicts raise 55000, never class 40);
- `amount > 0`; `from <> to`; description non-empty after trim;
- the new date must fall in a fiscal year (22023, same message as create);
- non-admin: both the stored and the new fiscal year must be `is_current`
  (mirrors wallet correction, `permissions.ts:294-305`); admin: any year;
- a changed wallet must be active (`private.transaction_wallet_guard_state`). An
  unchanged inactive wallet is allowed, mirroring the guard's rule for unchanged wallets;
- audit: automatic via the row trigger (two UPDATE rows).

---

## 5. Implementation plan

### 5.1 Migration (one file)

Name: `supabase/migrations/<ts>_issue71_transfer_edit_delete.sql`. `<ts>` must sort
after every migration on `origin/develop` at implementation time (today the newest is
`20261210150000_ensure_member_lifecycle_roles.sql`), e.g. `20261211100000`. Re-check
just before the merge.

Contents, in one `BEGIN; ... COMMIT;`:

1. **`private.accounting_system_user_id() RETURNS uuid`**: SECURITY INVOKER, `search_path = ''`,
   owner postgres, no grants to API roles. Called only from the definer RPCs below.
   `COALESCE((SELECT value::uuid FROM public.system_config WHERE key = 'accounting_user_id'), '9701edd2-bd9d-4d57-9dd6-7235686103bf'::uuid)`,
   then raises `'Accounting system user not configured'` (P0002) if no profile with that
   id exists.
2. **Fail-closed precheck DO block** (Issue #66 pattern): abort with an explicit
   message if the accounting profile is missing. If Q1 = backfill, also abort when any
   `transfer_id` group is inconsistent, so the backfill never runs on broken data.
3. **`CREATE OR REPLACE public.create_transfer(...)`, same signature** (old app stays
   compatible): body copied from `20261210140000...:14-88`, plus:
   - `created_by = approved_by = private.accounting_system_user_id()` (P1);
     `p_created_by` is kept but documented as ignored;
   - both wallets must exist and be active (22023 `Transfer wallet must be active`);
   - non-admin JWT caller: the target fiscal year must be `is_current` (42501). This is
     part of Q3; drop it if the user chooses otherwise.

   Restate REVOKE/GRANT.
4. **`public.update_transfer(p_transfer_id uuid, p_expected_from_version integer, p_expected_to_version integer, p_date date, p_amount integer, p_from_account_id uuid, p_to_account_id uuid, p_description text, p_remarks text DEFAULT NULL) RETURNS uuid`**:
   SECURITY DEFINER, `SET search_path = ''`, owner postgres.
   - Body starts with the standard password-change and Tier 7 guards
     (`20261210140000...:36-41`).
   - Requires `auth.uid() IS NOT NULL AND auth.role() = 'authenticated'` (no
     service-role path) and `public.is_accounting_or_admin()`.
   - Locks the legs `SELECT ... FROM public.transactions WHERE transfer_id = p_transfer_id AND deleted_at IS NULL ORDER BY id FOR UPDATE`,
     then runs the checks of section 4 and updates the negative and the positive leg.
   - Error messages are stable strings the action can map: `transfer_not_found` (P0002),
     `transfer_inconsistent` (55000), `transfer_conflict` (55000),
     `No fiscal year covers the transfer date` (22023), `transfer_past_fiscal_year` (42501),
     `Transfer wallet must be active` (22023), validation messages (22023).
   - `REVOKE ALL ... FROM PUBLIC, anon; GRANT EXECUTE ... TO authenticated;`
5. **`public.delete_transfer(p_transfer_id uuid, p_expected_from_version integer, p_expected_to_version integer) RETURNS integer`**:
   same guards, lock and consistency checks. Non-admin requires the stored fiscal year
   to be current. Deletes both legs and returns 2. Same grants.
6. **DB guard so single-leg operations are impossible at the DB level**: new trigger
   function `private.guard_transfer_legs()` (SECURITY INVOKER, `search_path = ''`).
   Trigger `guard_transfer_legs BEFORE INSERT OR UPDATE OR DELETE ON public.transactions FOR EACH ROW`.
   When `current_user IN ('authenticated', 'anon')`, it raises 42501
   `transactions: transfer legs change only through transfer RPCs` in these cases:
   - DELETE/UPDATE of a row with `OLD.transaction_kind = 'transfer' OR OLD.transfer_id IS NOT NULL`;
   - INSERT/UPDATE producing `NEW.transaction_kind = 'transfer' OR NEW.transfer_id IS NOT NULL`.

   Definer RPCs (`create_transfer`, the new RPCs, `delete_group_year_data`) run as
   postgres and are unaffected. `service_role` is also unaffected, consistent with the
   existing guard (`20261206140000...:59-61`). Return `OLD` for DELETE, `NEW` otherwise.
7. **Backfill** (only if Q1 = P1 with backfill):
   - `UPDATE public.transactions SET created_by = v_acct WHERE transaction_kind = 'transfer' AND created_by IS DISTINCT FROM v_acct;`
   - `approved_by = v_acct` only where `approval_status = 'approved'`;
   - the legacy-pending handling per Q1b.

   Post-condition DO block: no transfer leg left with a different `created_by`.
8. `COMMENT ON FUNCTION` for each new function.

### 5.2 Generated types

`lib/database.types.ts`: regenerate with `npx supabase@2.120.0 gen types typescript --local`
(match CI). Only the new `update_transfer` / `delete_transfer` entries should appear;
discard the known CLI view-nullability drift.

### 5.3 Permissions (`lib/roles/permissions.ts`)

- Keep `checkTransactionApproval`, `canEditTransaction`, `canDeleteTransaction` and
  `getTransactionRowPermissions` denying transfers. Single-leg ops stay impossible
  through `updateTransaction` / `deleteTransaction`.
- Add `getTransferRowPermissions(access, { isCurrentFiscalYear, isReadOnly }): { canEdit: boolean; canDelete: boolean }`:
  false for Tier 7, a read-only view, or non admin/accounting; admin always true;
  accounting only when `isCurrentFiscalYear`.
- Update `app/actions.ts:21` comment.

### 5.4 Server Actions (`app/(authenticated)/ledger/actions.ts`)

- `updateTransfer(params)` and `deleteTransfer(params)`, with zod schemas
  `updateTransferSchema` / `deleteTransferSchema` in `lib/validations.ts` (uuid ids,
  int versions ≥ 1, amount int ≥ 1, `from <> to`, date string, description min 1).
- Flow: validate → `resolveAuthWithRoles` → Tier 7 refusal → `isAdminOrAccounting`
  pre-check → RPC → map errors to Japanese messages:
  - 22023 no-FY → 「取引日に対応する会計年度がありません」;
  - `transfer_conflict` / `transfer_inconsistent` → 「他の操作で更新されています。再読み込みしてください」;
  - `transfer_past_fiscal_year` → 「過年度の資金移動を変更できるのは管理者のみです」;
  - inactive wallet → 「有効な財布を選択してください」;
  - P0002 → 「対象のデータが見つかりません」;
  - anything else → a generic failure.
- Log `{code, message}` only. Then `revalidatePath("/ledger")`.
- `createTransfer`: keep passing `p_created_by` (ignored by the DB); add mappings for the
  new inactive-wallet and past-year errors.

### 5.5 UI

- `components/ledger-view.tsx`: build `transferPairs: Map<transfer_id, { from: row; to: row }>`
  from the **unfiltered** `rows`. The wallet filter can hide one leg, but both legs are
  always in the same club/FY query result. Pass the map to the desktop table and the
  mobile cards.
- New `components/ledger/transfer-row-actions.tsx`: same DropdownMenu / sr-only
  「メニューを開く」 as `transaction-row-actions.tsx`.
  - 編集 opens `TransferForm` in edit mode.
  - 削除 opens an AlertDialog 「資金移動の削除」 with the text
    「移動元・移動先の2件をまとめて削除します。この操作は元に戻せません。」, then calls
    `deleteTransfer` and dispatches `ledger-refresh`.
  - No menu when the pair is incomplete.
- `components/transfer-form.tsx`: add controlled `open` / `onOpenChange`, `mode: "create" | "edit"`
  and `initialData` (transferId, versions, date, amount, from, to, description,
  remarks). The title and submit label change in edit mode. Wallet options = active
  wallets plus the currently assigned wallets (an inactive current wallet is shown but
  cannot newly be chosen).
- `components/ledger/ledger-desktop-table.tsx` / `ledger-mobile-cards.tsx`, for
  `transaction_kind === "transfer"`:
  - status cell → transfer badge 「処理済」 (no `ApprovalActions`);
  - action cell → `TransferRowActions` (instead of `TransactionRowActions`);
  - applicant/approver need no change under P1 with backfill (the name map already maps
    the accounting id to 「会計」). Under P2/P3, override to `ACCOUNTING_MEMBER_LABEL`
    for transfer rows.
- `lib/status-display.ts`: `TRANSFER_STATUS_DISPLAY` + `getTransactionStatusDisplay(status, kind)`.
  Optionally make the status filter treat 「処理済」 consistently (transfers are
  `approved`).
- `components/approval-actions.tsx:88-90`: remove the obsolete "将来拡張" comment.
- Docs: update `docs/club-wide-ledger-spec.md`. Its 承認フロー section still says
  transfers are created `pending` (`:264-272`). Add rows to the permission table for
  資金移動の編集・削除.

### 5.6 Tests

- **pgTAP**, new `supabase/tests/database/transfer_edit_delete.test.sql`:
  - create attributes both legs to the accounting system user, and the audit INSERT
    keeps the real actor;
  - update: happy path for both legs (amount, swap/change wallets, date within FY,
    description, remarks);
  - update: two audit UPDATE rows with `changed_by` = actor and `actor_kind = 'user'`;
  - stale version → 55000, with no change to either leg;
  - validation errors; inactive new wallet; no FY → 22023;
  - accounting on a past FY → 42501; admin on a past FY → ok;
  - member / leader / 部長 / 副部長 → 42501; Tier 7 → 42501; must-change-password → 42501;
    anon has no EXECUTE;
  - delete: both legs gone plus two audit DELETE rows; delete with an inconsistent group
    (one leg) → `transfer_inconsistent`;
  - direct `UPDATE`/`DELETE` of a single leg as accounting and as admin
    (`SET LOCAL ROLE authenticated`) → 42501;
  - direct INSERT of a `transfer`-kind row by admin → 42501;
  - `delete_group_year_data` still deletes transfer legs;
  - `private.accounting_system_user_id()` raises P0002 when the profile is missing.
- Update the registries: `definer_search_path.test.sql:101-115` (add both RPCs),
  `temp_password_gate.test.sql` and `read_visibility.test.sql` (new RPC refusals).
- Update requirement-changed assertions (**intentional, not weakening**; call this out
  in the PR so `verify_delegation.py`'s `weakened_tests` finding is explained):
  `transfers.test.sql:41-48,89-96` and `transaction_db_guards.test.sql:406-409`
  (`created_by`/`approved_by` now = the accounting system user).
- **Vitest**:
  - `tests/lib/roles-permissions.test.ts`: `getTransferRowPermissions` matrix (admin,
    accounting current/past, read-only, 部長, member, Tier 7), and keep the existing
    "prevents individual transfer operations" test;
  - `tests/actions/club-ledger-actions.test.ts`: `updateTransfer` / `deleteTransfer`
    validation, role refusal before the RPC, RPC argument shape, and each error mapping;
  - `tests/lib/transfer-validation.test.ts`: the new schemas;
  - `tests/lib/status-display` (or the existing file): transfer label 「処理済」;
  - a pairing helper test if pairing is extracted to `lib/`.
- **E2E**:
  - update `e2e/transfer-audit-logs.spec.ts:33-48`: 「処理済」, applicant/approver
    「会計」, menu present for accounting, `approved_by = accounting system user id`;
  - new `e2e/transfer-edit-delete.spec.ts`:
    - accounting creates → edits via the kebab on one leg (amount and to-wallet) →
      both legs updated (DB check through `localAdmin()`) → the audit viewer shows two
      更新 entries;
    - deletes → both legs gone → two 削除 entries;
    - 部長 sees no menu on transfer rows;
    - mobile viewport runs the same kebab flow.

### 5.7 Ordered steps

1. Read-only production precheck (section 7), with user approval.
2. Migration + pgTAP (`supabase db reset --local && supabase db lint --local --fail-on error --level error && supabase test db --local`).
3. Regenerate types.
4. Permissions + validations + Server Actions + vitest.
5. UI (status badge, `TransferRowActions`, `TransferForm` edit mode, pairing) + E2E.
6. Docs (`docs/club-wide-ledger-spec.md`).
7. Full gate: `npm run lint && npm run typecheck && npx vitest run && npm run build`;
   `E2E_PORT=3100 npm run e2e`.

---

## 6. Open questions for the user (recommended option first)

**Q1. How should 「会計」 as applicant/approver be realized?**
- (a) Store the shared 会計 account in applicant/approver for new transfers **and**
  rewrite existing transfer legs (recommended);
- (b) new transfers only, old ones keep the person's name;
- (c) display-only (the DB keeps the real person).

**Q1b. (if a or b) Old transfers created as 受付中 before auto-approval (if the
precheck finds any)?**
- (a) Leave them 受付中 and let accounting delete or re-create them through the new
  menu, so balances do not move silently (recommended);
- (b) mark them 処理済 (approved) in the migration, which changes wallet balances.

**Q2. What does 「削除」 do?**
- (a) Physically delete both legs; full copies stay in 変更履歴 (same as ordinary rows)
  (recommended);
- (b) soft delete (hidden but kept in the table, restorable by SQL);
- (c) add reversal rows (4 rows per cancelled transfer in the ledger).

**Q3. Who may edit or delete, and in which year?**
- (a) 会計: current fiscal year only (both the original and the new date); admin: any
  year. Apply the same current-year rule to new transfer registration by 会計
  (recommended, matches the existing D7 / wallet-correction rule);
- (b) everyone, admin included, current year only (the issue text);
- (c) (a) for edit/delete but leave registration unchanged.

**Q4. Which fields are editable?**
- (a) date, amount, source and destination wallets, 摘要, 備考. Applicant/approver/status
  stay fixed at 会計 / 会計 / 処理済 (recommended);
- (b) as (a), plus admins may reassign applicant/approver as on ordinary rows.

**Q5. Is a reason required for deletion?**
- (a) No, a confirmation dialog only, like ordinary rows (recommended);
- (b) a required reason, stored in the audit log (needs an extra `db_rpc` audit row
  with `operation_id`).

Treated as decided, not asked: 「処理済」 is a display label for transfers (DB stays
`approved`); edit is an atomic in-place update, not cancel + re-create; single-leg
direct writes are additionally blocked in the DB.

---

## 7. Risks

- **Production precondition (FK / attribution).** `system_config` is reportedly empty
  in production (`.claude/STATE.md:197`). The RPC falls back to the hardcoded id, so a
  profile with that id must exist in prod, or `create_transfer` starts failing (P0002)
  and the migration precheck aborts. Read-only prod checks before merge (SELECT only,
  user approval):
  - `SELECT key, value FROM system_config WHERE key = 'accounting_user_id'`;
  - `SELECT id, name, deleted_at FROM profiles WHERE id = '<resolved id>'`;
  - `SELECT approval_status, count(*) FROM transactions WHERE transaction_kind = 'transfer' GROUP BY 1`;
  - `SELECT transfer_id, count(*), sum(amount) FROM transactions WHERE transaction_kind = 'transfer' OR transfer_id IS NOT NULL GROUP BY 1 HAVING count(*) <> 2 OR sum(amount) <> 0 OR count(DISTINCT date) > 1 OR count(DISTINCT fiscal_year_id) > 1`.

  Also confirm Vercel `ACCOUNTING_SYSTEM_USER_ID` (when set) equals the DB-resolved id,
  or the ledger labels the account by its profile name instead of 「会計」.
- **Inconsistent legacy groups** (orphan legs, mismatched dates): the RPCs refuse them,
  and the menu hides them when the pair is incomplete. They need a manual SQL fix,
  reported by the precheck.
- **Backfill blast radius**: rewrites `created_by`/`approved_by` on every transfer leg in
  prod. Audit rows are attributed `actor_kind = 'unknown'`. Balances are untouched
  unless Q1b = (b). Transfers disappear from accountants' personal 経費申請 lists and
  dashboard counts (intended, but visible).
- **New DB guard**: any existing direct write by authenticated callers to transfer rows
  starts failing with 42501. The code search found none (`updateTransaction` /
  `deleteTransaction` already refuse transfers; bulk delete is a definer function), but
  the full pgTAP + E2E suites must run.
- **Release ordering**: the migration is backward compatible with the current app.
  `create_transfer` keeps its signature, the old app never writes transfer legs
  directly, and the new RPCs are additive. The new app needs the new RPCs. Deploy the
  DB first or together: approve the Production DB deploy right away, before or with the
  Vercel production deploy. The opposite order only breaks the new edit/delete buttons
  until the DB catches up; nothing corrupts. The migration timestamp must sort after
  everything on develop/staging at merge time (parallel sessions).
- **Concurrency**: both legs are locked in id order with `FOR UPDATE` plus version
  checks. This conflicts with nothing else because transfers cannot be subsidy-linked.
- **Behaviour change for accounting in past years (Q3 a)**: 会計 can no longer register
  a transfer dated in a past fiscal year; only an admin can.

## 8. Decisions (user, 2026-12-10)

- Q1 → (a): `create_transfer` stores the shared 会計 system user as `created_by` and `approved_by`; the migration backfills existing transfer legs the same way. The real actor stays in `audit_logs.changed_by`.
- Q1b → (a): legacy pending (受付中) transfer legs are left untouched by the migration; accounting deletes or re-creates them through the new menu.
- Q2 → (a): 「削除」 physically deletes both legs via `delete_transfer`; the row audit trigger keeps the DELETE snapshots.
- Q3 → (a): 会計 may edit/delete only when both the stored and the new fiscal year are current, and the same current-year rule applies when 会計 creates a transfer; admins may act on any year.
- Q4 → (a) (assumed, recommended default): editable fields are date, amount, from/to wallet, 摘要, 備考; applicant/approver/status stay 会計 / 会計 / 処理済.
- Q5 → (a) (assumed, recommended default): no deletion reason; a confirmation dialog only, like ordinary rows.
