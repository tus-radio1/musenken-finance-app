# PR8 spec review — `.claude/docs/plans/subsidy-pr8-spec.md`

Date: 2026-12-09. Reviewer: general-purpose-opus (read-only inspection of branch
`feat/subsidy-pr8a-migration` at `07db550`; no code, migration, test or database
operation was run; no remote database was queried; no Codex/CLI agent used).

## Verdict: **fix-first**

The RPC contract, lock order, SQLSTATE policy, definer/ACL/audit rules, dry-run
discipline, report-delta formula and release staging are sound and match the
deployed PR4–PR7 code. Three spec defects must be corrected before 8a starts;
all three are small text changes. None of them changes the recommendation of
Q1–Q5 or Q7; Q6 must be reframed (S2).

Checked and found correct (no finding):

- Report delta. `get_budget_usage` legacy rows: virtual expense = `actual_amount`
  for V/C/S/D/U when > 0 (counted as spent, `'refunded'`), virtual income =
  `approved_amount` for V/C/S/D when > 0
  (`supabase/migrations/20261208110000_subsidy_pr4_budget_usage_dual_mode.sql:31-73,77-84`;
  `lib/ledger-subsidy.ts:18-24,133-150`). With FK rows excluded by the blocker,
  the virtual rows' group is the item group, so spec §4.1/§7.6 is exact.
  Attaching an existing 経費申請 adds no delta (it is already a counted row).
- Mode flip by the definer RPC passes every subsidy_items trigger: S3/S4 are
  API-only (`20261208100000_subsidy_pr4_link_foundation.sql:787-808`), S6 only
  linked→legacy (`:816-823`), PR6c content guard returns for non-API or
  `OLD.ledger_mode <> 'linked'` (`20261208170000_subsidy_pr6_linked_item_guards.sql:96-100`),
  filing freeze only when `OLD.filing_locked` (`20261208180000_subsidy_pr7_grants.sql:45-60`),
  revision guards allow `postgres` (`20261208140000_subsidy_pr5_purchase_rpcs.sql:95-121`;
  `20261208180000_…:15-34`). Version bumps once (`20261208120000_subsidy_pr2_status_rpc.sql:10-41`).
- Link inserts in the same transaction as the flip satisfy the deferred PR4
  invariants (no status constraint in I1–I6; new-link check requires live +
  linked at commit) (`20261208100000_…:538-647,650-692`). The 未執行 attachment
  therefore needs no guard change, as the spec claims.
- Transaction `UPDATE … subsidy_purchase_revision + 1` as owner passes PR4 T2/T6,
  PR5c (`20261208150000_…:35-37`), 7c `a_guard_subsidy_grant_direct_writes`
  (`20261208190000_…:88-93`, bypass for non-API roles) and 7a received-grant
  guards; it is the same write `link_existing_subsidy_purchase` already does
  (`20261208140000_…:1430-1436`).
- Lock order "transactions by id, then items by id" is consistent with
  `link_existing_subsidy_purchase` (`:1354-1410`), linked `set_subsidy_status`
  (transactions FOR SHARE then item, `20261208170000_…:430-446`), legacy
  `set_subsidy_status` / `soft_delete_subsidy_item` (item only), and the
  deferred invariant (tx FOR NO KEY UPDATE then items FOR SHARE, all already held).
  The §11.2 race outcomes follow from these.
- `set_subsidy_status` legacy branch re-checks `ledger_mode` under the item lock
  and raises 55000 (`20261208170000_…:281-292`); linked classifier rules after
  conversion (O6, reopen U→V = warn, V→U allow) are as the spec states
  (`20261208160000_…:352-388` + 7a overlay `20261208180000_…:1342-1384`).
- `decide_linked_purchase` approve/refund has no item-status requirement, so a
  converted 未執行 item can be reimbursed; receipt confirmation needs 審査通過
  (`20261208140000_…:1990-1993`; `20261208160000_…:230-232`). Spec §9 correct.
- Inventory SQL §4.3 is SELECT-only, uses columns/enums that exist
  (`subsidy_items.fiscal_year_id integer → fiscal_years.year`,
  `approval_status` has `accepted`/`receipt_received`/`refunded`,
  `00000000000000_initial_schema.sql:16-24,79-84,116-131`), includes
  soft-deleted rows, and `is_current` is unique (partial unique index,
  `20261204170000_…:23-24`). `audit_logs.record_id` is text
  (`20261204150000_…:4`) so V1 works.
- Backward compatibility of 8a with the deployed PR7 app: new objects only, no
  new column on existing tables, no conversion possible before the flag (Q2 = A).

---

## Must fix before 8a (S)

### S1 — Conversion row FK blocks an applicant's hard delete of a converted 受付中 item

- Spec: §5.2 (`subsidy_item_id … REFERENCES public.subsidy_items(id) ON DELETE RESTRICT`),
  Q1 = A (convert 受付中/受付済/申請中 now), §11.1/§11.4 (no test).
- Evidence: non-admin applicants **hard-delete** their own 受付中 item
  (`app/(authenticated)/subsidies/actions.ts:366-376`, policy
  `supabase/migrations/20261022140000_add_subsidy_items_delete_own_pending.sql:19-26`;
  owner decision "applicant may delete own pending application",
  `.claude/STATE.md:256`). A converted 受付中 item has no links or filings, so
  the conversion row is the only RESTRICT reference; the DELETE fails with
  23503 and the user sees the generic 「申請の削除に失敗しました」
  (`actions.ts:378-384`). This silently breaks an existing member feature for
  every converted 受付中 item.
- Fix (recommended, no user decision needed): drop the FK; keep
  `subsidy_item_id uuid NOT NULL UNIQUE` as a plain identifier (same model as
  `audit_logs.record_id`), state that the conversion record and its `db_rpc`
  audit row outlive a later hard delete, make V2 a LEFT JOIN, and add tests:
  pgTAP "applicant hard-deletes own converted 受付中 item → 1 row deleted,
  conversion row retained"; E2E step in §11.4. (Alternatives, both worse:
  exclude 受付中 from Q1 = A, which changes a user decision; or switch the
  applicant delete to soft delete, which changes released app behaviour.)

### S2 — Q6 / §14 re-open 7c N1 and N4, which are already fixed

- Spec: Q6 option A, §5.1 ("7c N1/N2 `COMMENT ON` statements"), §12.1 8a row
  ("7c N4 test"), §11.1 item 18, §14 rows 7c N1 and 7c N4, R10.
- Evidence: commit `81be1d5` ("N1: マイグレーションの説明を訂正 … N4: … 実際の
  トリガー一覧で確かめる内容に置き換えた。… エラーメッセージも固定した"). The
  migration comment already says "caller-settable bookkeeping, not business
  data" (`supabase/migrations/20261208190000_subsidy_pr7_grant_write_guards.sql:10-15`);
  the test now checks the real `pg_trigger` list
  (`supabase/tests/database/subsidy_grant_write_guards.test.sql:214-224`) and
  pins the grant_revision message (`:524-531`). `.claude/STATE.md:286` lists
  the open nits as "7b N3/N5/N7, 7c N2/N3" only. The `:218-220` / `:505-507`
  line references in §14 are stale.
- Fix: remove 7c N1 and 7c N4 from Q6, §5.1, §11.1 (18), §12.1 and §14; 8a then
  carries only the 7c N2 `COMMENT ON FUNCTION private.transaction_has_any_grant_link(uuid)`
  and touches no existing test file. Reframe Q6 as "7b N3/N5/N7 and 7c N2/N3".

### S3 — Inventory RPC cannot see soft-deleted items for 会計; parity test as written cannot pass

- Spec: §6 ("Reads current-FY items (live and soft-deleted, counted only)",
  "Soft-deleted items appear only with id, deleted: true …"), §11.1 item 17
  (literal §4.3 query vs RPC "return the same class/reason per item").
- Evidence: the RPC is `SECURITY INVOKER`; the subsidy_items SELECT policies
  expose deleted rows to admin only
  (`supabase/migrations/20261204180000_enforce_read_visibility.sql:311-327`:
  permissive policy requires `deleted_at IS NULL`; restrictive policy allows
  deleted rows only under `is_admin()`). The §4.3 query runs as `postgres`
  (RLS bypassed). Legacy FK rows that are soft-deleted are likewise hidden from
  会計 by the transactions policy (`:287-291`).
- Fix: state that soft-deleted items (and deleted FK rows) appear in the RPC
  only for admin and are absent for 会計; the 8b screen labels the summary
  accordingly ("削除済みは管理者のみ表示"). Split test 17: (a) as admin, RPC =
  literal §4.3 per item; (b) as 会計, RPC = §4.3 minus soft-deleted rows; (c)
  RLS candidate case as already written. Do not make the RPC definer.

---

## Nits (N)

- **N1 (§8, §7.3).** `private.subsidy_purchase_actor()` raises
  `subsidy_purchase_permission_denied` for inactive/Tier 7 actors
  (`20261208140000_…:170-176`), not `subsidy_conversion_permission_denied`.
  Either map that key in §8 or catch and re-raise; pin the expected key per row
  in the §11.1 (5) auth matrix.
- **N2 (§7.5 transaction rules, §8).** `link_existing_subsidy_purchase` refuses a
  transaction whose `fiscal_year_id` is null/unknown with
  `22023 subsidy_purchase_fiscal_year_invalid` (`20261208140000_…:1365-1371`).
  Add the rule and the key; add a pgTAP row.
- **N3 (§7.2).** No cap on `p_verified_transactions` length. PR5 parsers cap at
  100 (`20261208140000_…:346`). Cap (e.g. 1..20, empty allowed) and add to
  test 9.
- **N4 (§7.4/§7.8).** Translate `unique_violation` (e.g. UUID collision on
  `conversion id` / `operation_id`) to 55000, as 7a did for grant create
  (`.claude/STATE.md:286`, 13a5297). Never reachable on the normal path.
- **N5 (§5.1, §12.3).** Make the post-condition `DO` block re-assert the flag is
  exactly `'false'` at the end of the migration (PR6c/7a/7c pattern,
  `20261208170000_…:694-700`, `20261208190000_…:183-188`) and assert no business
  state changed (0 conversions, 0 linked items, item mode distribution
  unchanged; PR7 precedent `20261208180000_…:1281-1283`). State again that a
  post-flip fix-forward must not copy these assertions.
- **N6 (§5.2).** Copy the filings `BEFORE TRUNCATE` immutability trigger
  (`20261208160000_…:106-108`); "no TRUNCATE grant" does not stop the owner.
  Consider a CHECK on `classification` against the §4.2 reason set and
  `jsonb_typeof = 'object'` on `legacy_virtual` / `report_delta`.
- **N7 (§4.2/§4.3, Q5).** A 審査通過 legacy item with an item receipt but
  実経費額 0/null is classified `approved_no_purchase` (convertible, attach
  optional). Its purchase was never counted, so nothing "drops", but after
  conversion the item receipt is reference-only and nothing forces the
  purchase to be recorded — the same harm Q5 = A guards against. STATE already
  shows such rows exist for 未執行 (`.claude/STATE.md:269`, "2 have a receipt
  file but actual 0"). Add a `needs_manual_action:receipt_without_actual`
  class for 審査通過 (and mention it in Q5), or at least a blocker requiring an
  explicit acknowledgement.
- **N8 (§4.3 output).** Queries (1)/(2) print `expenses_delta`/`income_delta`
  for non-convertible rows (e.g. `paid_stays_legacy`), which reads as an effect
  that will never happen. Zero them outside `convertible`/`needs_manual_action`,
  or rename to `legacy_contribution_*`. Add `status` to (2)'s GROUP BY so the
  result reconciles with the Q1 status counts; the "Expected picture" should
  note that soft-deleted rows move to `soft_deleted` (so e.g. 受領済 may show
  fewer than 13).
- **N9 (§9 `delete_group_year_data` row).** It refuses only group-years whose
  *transactions* carry links (`20261208100000_…:885-891`) and never deletes
  subsidy_items. A converted item without attachments does not block it.
  Correct the sentence.
- **N10 (§13 R4).** The grant dialog pre-selects a wallet only when exactly one
  active bank wallet exists (`lib/subsidy-grant.ts:364-372`). R4 should check
  "exactly one active `bank`" (or accept manual selection).
- **N11 (Q1 framing).** (a) Design §9 step 4 says 領収書提出済 items "lock
  first" (i.e. convert with lock) and 受領済 "stay legacy until the real
  payment is confirmed" (`.claude/docs/plans/subsidy-ledger-design.md:406-414`).
  The spec's "提出済 stays legacy" is a deviation; say so in Q1 (prod has 0 such
  FY2026 items, so impact is nil). (b) For 未執行 reimbursements the existing
  tape-measure procedure (ordinary 経費申請 + item 実経費額 → 0,
  `.claude/STATE.md:279,281`) remains an alternative with no conversion; list
  it in Q1's cons/alternatives so the user sees it was considered. (c) "About 9
  conversions" uses counts that include soft-deleted rows.
- **N12 (Q5 framing).** Option A creates a new pending 経費申請 for a purchase
  that legacy counted as a virtual expense; until the conversion runs, the
  group shows both (virtual 支出 + 申請中). Also note the wallet effect that
  appears when the attached 経費申請 is later reimbursed (legacy virtual rows
  had none). Runbook: convert immediately after the member files.
- **N13 (§9 FK race).** Applies to Data API UPDATE of `subsidy_item_id` too
  (T1 on UPDATE, `20261208100000_…:443-451`), not only INSERT; the item
  FOR UPDATE lock does not close it because T1 runs before the RI check.
  Residual-risk wording is otherwise right.

---

## Open decisions Q1–Q7

| Q | Assessment |
|---|---|
| Q1 | Recommendation stands. Add N11 (a)(b)(c). If the main agent picks a fix for S1 other than dropping the FK, Q1 = A must say converted 受付中 items can no longer be deleted by their applicant. |
| Q2 | Fair. No change. |
| Q3 | Fair. No change. |
| Q4 | Fair. No change. |
| Q5 | Recommendation stands; add the receipt-without-actual case (N7) and the double-count window / wallet note (N12). |
| Q6 | **Reframe** (S2): options apply to 7b N3/N5/N7 and 7c N2/N3 only. |
| Q7 | Fair. Optional addition to its cons: if the staging flag is left `'true'`, staging stops mirroring prod for later releases until the prod flip. |

No new user decision is required if S1 is fixed by dropping the FK.
