# PR8 8b (app) review — `e501d9a` vs `bae4dd4`

Reviewer: general-purpose-opus (read-only; no Codex/CLI, no `.env*`, no remote DB,
no `db reset`, no Playwright). Spec: `.claude/docs/plans/subsidy-pr8-spec.md`
§10, §11.3, §11.4, §13, §14; `pr8a-review.md` N1/N2.

## Verdict

**fix-first (tests and gate evidence only).** I found no runtime defect. With the flag
at `'false'`, the build is backward compatible with the deployed 8a DB:

- The RPC argument shape matches `convert_subsidy_to_linked`.
- Execution sends exactly the 5 delta keys.
- Execution is impossible while the flag is off, in both the UI and the RPC.
- Legacy-item edits are unchanged.
- Production has 0 linked items, so the R5 and grant-nit changes have nothing
  to act on yet.

The blocker is scope. Most of the §11.3 Vitest plan and the §11.4 E2E plan for an
**irreversible** data operation is missing. The two §14 nits that the spec says need
Vitest (7b N3, N5) have no tests. Gate R5 (§10.3) has no E2E evidence.

If the user explicitly accepts it, shipping the code flag-off now is low-risk, with
S1/S2 made a hard precondition of 8c (R5/R6). That is the user's call, not the
reviewer's.

Local checks run: `npx tsc --noEmit` pass; `eslint` on the new files pass;
`vitest run` on the 4 new and changed test files pass (20 tests). I did not run
pgTAP, the concurrency script or E2E.

## Must fix (S)

### S1 — §11.4 E2E mostly missing (blocks R5/R6 evidence)

`e2e/subsidy-conversion.spec.ts:1-78` covers only part of the plan:

- #5: flag off, preview shown, execute disabled.
- Part of #1: convert without attachment and check the conversion row and the mode.
- #7: applicant only.
- Part of #9: mobile layout, flag-off preview only.

Missing:

- #1 tail: ledger virtual rows disappear; 予算残 changes by the previewed delta;
  the applicant then sees 「購入を記録」.
- #2: 未執行 item with a member's pending 経費申請. Covers attachment, the
  「支援金対象外（未執行）」 badge, and approve/reimburse.
- #3: 審査通過 with 実経費額 > 0, and `receipt_without_actual`. Blocked without an
  attachment, succeeds with one.
- #4: 受領済 / 提出済 / 却下 listed as not convertible, with their reasons.
- #6: stale preview after a concurrent edit leads to the reload prompt.
- #7: Tier 7 redirect.
- #8: the linked-item edit dialog hides 実経費額, 受領日 and 領収書, and 算定額 is
  read-only. This is gate R5 / §10.3.
- §10.3 bullet 3: `/subsidies` 「購入を記録」, the `/applications` 内訳 section,
  and the ledger badges on converted items.
- #10: applicant hard-deletes a converted 受付中 item; the conversion row remains
  (review S1 of the spec).

**Fix:** add these cases to the spec file. Reuse `localAdmin`/`seedSubsidyItem`,
plus `localUserClient` for the RLS read. Seed 経費申請 rows the way
`e2e/subsidy-purchase.spec.ts` does.

### S2 — §11.3 Vitest and §14 nit tests missing

New tests cover only the schema decoders, the audit summary
(`tests/lib/subsidy-conversion.test.ts`), the 5-key delta
(`tests/actions/subsidy-conversion-actions.test.ts`), 7b N7 and 7c N3.

Missing:

- Preview invalidation on allocation, reason and search changes.
- Execute disabled without a fresh executable preview, the checkbox or the flag.
- Status-specific attachment UI: hidden for 受付中/受付済/申請中; 「（移行に必須）」
  for 未執行, for 審査通過 with 実経費額 > 0, and for `receipt_without_actual`.
- `55000` leads to the reload prompt with no retry, plus the double-submit guard
  (`components/subsidy/conversion-preview-dialog.tsx:51-82`).
- Inventory read failure renders `ErrorState`, never an empty list
  (`lib/subsidy-conversion-data.ts:5-6`, `conversion/page.tsx:28`).
- The 「削除済みは管理者のみ表示」 label and the `receipt_without_actual` label.
- `synthesizeLedgerRows` parity with the previewed rows.
- The manage edit dialog hides legacy fields for linked items and leaves legacy
  items unchanged (`manage-edit-dialog.tsx:154,323,336-352,395-404`,
  `client-page.tsx:349-388`).
- The new guard mapping in `lib/subsidy-status.ts:298-301`.
- Action auth: Tier 7 or a non-manager is refused before any RPC call; dry-run
  does not revalidate; applied runs revalidate the 7 paths
  (`conversion-actions.ts:23,43-45`).
- Error-key mapping: every §8 key resolves to a non-generic message.
- **7b N3** (`grant-confirm-dialog.tsx:46-54`, `use-grant-operation.ts:66-76`) and
  **7b N5** (`grant-entry-dialog.tsx:90-99,119,128,293`). §14 requires Vitest for
  both, and neither has one.

**Fix:** add component/action tests (`tests/components/…`, `tests/actions/…`)
following the existing grant-dialog and purchase-action test patterns.

## Nits (N)

- **N1 — `accounting_group_id` nullable app-side** (`lib/subsidy-conversion.ts:12,26`).
  The null case is unreachable. `subsidy_items.accounting_group_id` is `NOT NULL`
  (`00000000000000_initial_schema.sql`, `lib/database.types.ts` `Row` is
  `string`). If it were null, the dry-run would already raise
  `42501 subsidy_group_filing_denied`, because `can_file_into_group(NULL)` is
  false (migration `:751`). The user would see 「この会計グループでは操作できません」
  before any delta exists, so execution can never send a null group. If a crafted
  payload did, the RPC parser rejects it with `subsidy_invalid_input` (`:370`),
  shown as 「入力内容を確認してください」. **Fix:** make both schemas `id`
  (non-null) to document the contract.
- **N2 — reused-key text differs from spec §8.** `subsidy_purchase_permission_denied`
  falls back to 「この購入を操作する権限がありません」. Spec: same text as
  `subsidy_conversion_permission_denied`. **Fix:** add the key to
  `conversionMessages` (`lib/subsidy-conversion.ts:78-107`).
- **N3 — wording drift from §8.** Three messages differ:
  - `subsidy_conversion_purchase_not_allowed` reads 「承認前の申請には…」
    (`:104`). 「承認」 suggests 経費申請 approval. Spec: 「審査通過前の申請には…」.
  - `conflict` (`:80`) and `preview_stale` (`:81`) drop 「されています」 and
    「確認した時点から」.
  - The §7.9 warnings omit the ¥ amounts (`:82-90`).

  **Fix:** use the spec text, and interpolate the amounts from `legacy_virtual` and
  the allocation total.
- **N4 — admin-only deleted rows** (`conversion/client-page.tsx:40-46,50`). Deleted
  rows are counted in 「移行対象外（N件）」 but never listed, so the heading count
  exceeds the rows shown. `soft_deleted` has no reason label. **Fix:** render
  「削除済み（n件・管理者のみ）」 as its own line, and exclude deleted rows from
  the class count.
- **N5 — blockers are not tied to their 経費申請**
  (`conversion-preview-dialog.tsx:133-136`). Transaction blockers carry
  `transaction_id`, but the list shows only the message. With several attachments,
  会計 cannot tell which one failed. **Fix:** prefix the candidate's date and
  description.
- **N6 — duplicate flag message.** With the flag off, 「新しい管理方式が有効に
  なってから移行できます」 renders twice: once from the `!flag` line `:139`, and
  once from the blocker list. The E2E uses `.first()` to work around it.
  **Fix:** filter `subsidy_linked_feature_disabled` out of the blocker list
  whenever `!flag`.
- **N7 — the conversion link is shown to every non-Tier-7 viewer of
  `/subsidies/manage`** (`manage/page.tsx:111`). The page itself only redirects
  Tier 7. Spec §10.1 says "for 会計/admin". **Fix:** wrap the link in
  `canManageSubsidies(access)`.
- **N8 — conversion-row read error is ignored** (`manage/page.tsx:72-75,130`). If
  the read fails, the 「移行済み」 badge silently disappears. Low impact; log the
  error, or treat it like `grants` (null means unknown).
- **N9 — audit summary shows a raw transaction UUID**
  (`lib/audit-log-display.ts:177`). Acceptable, but inconsistent with the
  name-first grant summaries.
- **N10 — the runbook rollback is incomplete**
  (`docs/manual/subsidy-migration/flag-on-runbook.md:39`). It says completed
  migrations and links are kept. It does not say what spec §12.1 adds: while the
  flag is off, new 購入を記録 / 既存経費申請の紐付け / 支援課入金の登録 also
  stop, and only maintenance of existing linked items continues. **Fix:** add
  one sentence.
- **N11 — after a stale or failed execute, the dialog forces a full reload**
  (`conversion-preview-dialog.tsx:76`). This is stricter than spec §10.2
  ("re-preview") and is safe. It does discard the typed allocations and reason,
  which is acceptable.

## Verified (no finding)

- **R5 / §10.3.**
  - For linked items the client stops sending `approved_amount`,
    `actual_amount`, `receipt_date` and `receipt_url`. It skips the upload and
    keeps the local state from the row (`client-page.tsx:349-388,422-439`).
  - The dialog hides 受領日, 実経費額 and 領収書, makes 算定額 read-only, and
    shows the required note.
  - The server action (`manage/actions.ts:156-245`) still accepts those fields.
    The PR4 S4 trigger (`20261208100000_…:800-807`) refuses them, and the refusal
    now maps to 「新しい管理方式の申請は、この項目を直接変更できません」
    (`lib/subsidy-status.ts:298-301`). That matches the spec's "fallback" design.
  - Legacy and filing-locked paths are unchanged.
- **Conversion action.**
  - Zod input is strict: ≤ 20 entries, positive int32 allocations, reason 1–1000
    trimmed.
  - Auth is resolved before the RPC; Tier 7 and non-会計/admin are refused; the
    RPC re-checks.
  - The RPC args match the 7-parameter signature exactly.
  - Revalidation (7 paths) runs only after `applied`.
  - The result is strictly decoded and `dry_run`/`applied` are cross-checked.
- **Error-key mapping.** Every §8 key resolves to Japanese: directly in
  `conversionMessages`, or through the `purchaseErrorKey` fallback, which needs
  SQLSTATE ∈ {42501, P0002, 55000, 22023}. Blockers default to 42501, so reused
  keys resolve. 23514 maps to the generic invariant message.
- **Preview binding.**
  - Execute sends the stored `preview.input` together with `report_delta` from
    that same dry-run.
  - Every edit of allocation, reason or search calls `invalidate()`.
  - Item and transaction versions are bound through `expected_*`. On a mismatch,
    dry-run and execute raise `55000` and the UI shows the reload prompt.
  - A delta mismatch raises `subsidy_conversion_preview_stale`.
  - There is no auto-retry, and `inFlight` guards against double submit.
  - Execute is disabled unless `flag`, the checkbox and `can_execute` all hold;
    the RPC refuses execution with the flag off.
- **Inventory screen.**
  - The read uses the invoker RPC with the user client and fails closed to
    `ErrorState`.
  - Soft-deleted rows are admin-only through RLS and are labelled (see N4).
  - `possible_double_count` is shown as informational text only.
- **Search.** RLS-scoped. LIKE wildcards are escaped. Results are filtered to
  live, non-transfer, non-FK, receipted expenses with remaining capacity and no
  grant link, excluding refunded expenses that are already linked. The RPC stays
  authoritative.
- **Grant nits.**
  - 7b N3: `invalid_input` together with an overpayment ack shows 「確認内容が
    変わりました。確認し直してください」, resets the ack and drops the preview.
  - 7b N5: the evidence is discarded on a definite failure, on file change, and
    on close without success; never on an uncertain result (`uncertainKey`
    check).
  - 7b N7: candidates are filtered by `can_file_into_group`, the RPC's own
    predicate.
  - No other behaviour change in `grant-*`, `use-grant-operation.ts`,
    `lib/subsidy-grant-data.ts` or `app/actions.ts`.
- **Test edits.** The message change in
  `tests/actions/subsidy-purchase-direct-refusal.test.ts:25` is the intended 7c N3
  wording; the assertion strength is unchanged and no other occurrence remains.
  - `localUserClient` (`e2e/support.ts:67-83`) goes through `localAdmin()` and
    `localAnon()`, which both enforce the http + loopback guard. It is safe.
  - Flag mutation in E2E is restored in `afterEach`, and Playwright runs with
    `workers: 1`.
- **8a N1** (concurrency script). The fixed `pg_sleep(1.2)` is replaced by
  committing A only after B is observed in `pg_blocking_pids`, or after the
  sampler file exists. If B never blocks, A fails via `1/0`, and `wait $pid_a`
  catches it. The removed `PR8_B_DID_NOT_WAIT` assertion is subsumed, so the
  test is not weakened.
- **8a N2** (pgTAP). Execution-path `throws_ok` was added for the tx rules
  t=10,11,12,14,15,20,23,24 with SQLSTATE/key. The file uses `no_plan()`. The
  remaining rules were already pinned on execution.
- **Manuals.** `flows.md`, `by-screen.md`, `by-role.md`, `features.md` and the new
  `flag-on-runbook.md` cover the §10.4 points:
  - 予算残 drops by 算定額 until the payment is confirmed; the 未執行 double count
    ends.
  - Wallets and past years are unchanged.
  - Shared-receipt order.
  - Convert right after the 経費申請 is filed.
  - 提出済/受領済 finish in the old way.
  - The runbook covers the user-run flip SQL (guarded `AND value = 'false'`, 1
    row), the rollback SQL, V1–V9 identical to §12.5, and the R2/R4 baseline
    queries. Rollback states that converted items stay linked (see N10).
  - The Japanese reads naturally.

## Checklist (spec §10 / §11 / §14)

| Item | Status |
|---|---|
| §10.1 `lib/subsidy-conversion.ts` schemas, maps, labels | done (labels live in the client page) |
| §10.1 `lib/subsidy-conversion-data.ts` fail-closed | done |
| §10.1 `conversion-actions.ts` preview/execute, no service role, revalidate after applied | done |
| §10.1 conversion page + client, flag state, 「削除済みは管理者のみ表示」 | done (N4) |
| §10.1 preview dialog | done |
| §10.1 manage edit dialog / client page linked-field fixes | done |
| §10.1 「移行済み」 badge (desktop/mobile) + link for 会計/admin | done (N7, N8) |
| §10.1 audit label + delta/attached/reason | done |
| §10.1 `database.types.ts` | already regenerated in 8a; compiles |
| §10.2 (1)–(8) and preview discipline | done (N3, N5, N6, N11) |
| §10.3 edit dialog + guard message mapping | done |
| §10.3 `/subsidies` 「購入を記録」, `/applications` 内訳, ledger badges for converted items (E2E) | **missing** (S1) |
| §10.4 manuals + runbook | done (N10) |
| §11.3 Vitest | **mostly missing** (S2) |
| §11.4 E2E #1 (partial), #5, #7 (applicant), #9 (partial) | done |
| §11.4 E2E #1 tail, #2, #3, #4, #6, #7 (Tier 7), #8, #10 | **missing** (S1) |
| §14 7b N3 code / Vitest | done / **missing** (S2) |
| §14 7b N5 code / Vitest | done / **missing** (S2) |
| §14 7b N7 code / Vitest | done / done |
| §14 7c N3 code / test | done / done |
| pr8a N1 concurrency wait | done |
| pr8a N2 execution SQLSTATE pins | done |
