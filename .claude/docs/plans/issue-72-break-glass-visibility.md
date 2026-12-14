# Issue #72: Make admin self-row approval changes visible (break-glass review)

Status: design ready for implementation (2026-12-14). Branch: `feat/issue-72-break-glass-visibility`.

## 0. Decided policy (user, 2026-12-14; not re-opened here)

A global admin KEEPS the break-glass path: in the edit form they may change approval fields
(`approval_status` / `approved_by` / `approved_at` / `rejected_reason`) on their OWN transaction.
Instead of forbidding it, every such change must be easy to find on the 変更履歴 (`/audit-logs`)
screen: a filter plus a highlighted display, so other admins / 会計 can review them periodically.
Issue completion criterion: code, pgTAP, and documentation agree on this policy.

## 1. Current state (verified)

| Item | Finding |
|------|---------|
| App path | `app/actions.ts` `updateTransaction` (~L775-813). `isOwnRow = transaction.created_by === auth.profileId \|\| newCreatedBy === auth.profileId`; `canSetApprovalFieldsDirectly` (`lib/roles/permissions.ts:196`) returns `true` for admins. No app-side audit write any more (removed in commit `4f8d26b`; `lib/audit-log.ts` deleted). |
| DB guard | `public.guard_transactions_write()`, latest body in `supabase/migrations/20261206140000_issue94_wallet_selection.sql` (L83-85): `IF NOT public.is_admin()` exempts admins from the creator / approval-field checks. Its comment "the break-glass audit are enforced by the app" is stale (the trigger records it now). `public.is_admin()` latest body: `supabase/migrations/20261204180000_enforce_read_visibility.sql:89` (admin role, not tier7, no pending password change). |
| Audit trigger | `private.audit_row_change()`, latest body in `supabase/migrations/20261208100000_subsidy_pr4_link_foundation.sql` L104-269 (no later redefinition; checked with grep across `supabase/migrations`). AFTER INSERT/UPDATE/DELETE row trigger on `transactions`; writes a full `to_jsonb` snapshot of OLD/NEW into `old_data`/`new_data`, `changed_by = auth.uid()` (NULL for service/system), `actor_kind`, `source = 'db_trigger'`. It runs in the same transaction, so an audit failure aborts the write (fail closed, covered by `audit_log_integrity.test.sql`). |
| Marker | The marker survived the move to the DB: L241-254 of the 20261208100000 body sets `new_data.break_glass = "admin_self_row_correction"` when `TG_OP = 'UPDATE' AND actor_kind = 'user' AND is_admin() AND OLD.created_by = auth.uid() AND` any of the four approval fields changed. pgTAP: `supabase/tests/database/audit_log_integrity.test.sql` L172-181 (3 assertions). |
| Legacy rows | Before 2026-12-04 the app wrote two `source = 'legacy'` rows per break-glass edit, both with `new_data.break_glass = "admin_self_row_correction"`; the first also had `new_data.phase = "intent"` (written before the UPDATE, so it can describe an attempt that then failed). Same JSON key, same value. |
| UI | `app/(authenticated)/audit-logs/page.tsx`: server component, GET `FilterForm` with `table` / `action` / `actor` / `from` / `to`; params parsed by `auditLogParamsSchema` in `lib/audit-log-display.ts`; query on the user's client (RLS: admin + 会計, `supabase/migrations/20261025110000_audit_logs_select_accounting.sql`). The marker is currently shown only as a raw `break_glass` diff line inside the collapsed details. No filter, no highlight. |
| Local DB | Running, but at migration `20261212100000`; run `supabase db reset --local` before pgTAP. |

### Gaps in the current marker (why it is not yet "robust")

The trigger predicate is narrower than the app's own definition of "own row":

1. **Reassign-to-self + decide in one save.** The edit form lets an admin set `created_by` to
   themselves and change `approval_status` in the same UPDATE. The app treats this as own-row
   (`newCreatedBy === auth.profileId`), but the trigger checks only `OLD.created_by`, so no marker.
2. **Take-over of an already decided row.** Admin approves a member's row (legitimate, unmarked),
   then later reassigns `created_by` to themselves with no approval-field change → the result is an
   admin-owned approved row and no marker anywhere. (Chain: own pending row → reassign to a member →
   approve as "other" → reassign back.)
3. **Direct Data API INSERT.** The guard exempts admins on INSERT, so an admin can insert their own
   row already `approved` through PostgREST. `createTransaction` always inserts `pending`, so this is
   API-only, but it is a self-approval with no marker.

## 2. Decision 1: identification predicate

**Use the DB-side marker that already exists, widened to cover the gaps. Identify rows at read
time with one JSON equality:**

```
audit_logs.new_data ->> 'break_glass' = 'admin_self_row_correction'
```

supabase-js: `query.eq("new_data->>break_glass", "admin_self_row_correction")`.
This one predicate matches both trigger rows (from 2026-12-04) and legacy app rows (before).

### Marker condition written by the trigger (new)

Set `new_data.break_glass = "admin_self_row_correction"` when ALL of:

- `TG_TABLE_NAME = 'transactions'`
- `v_actor_kind = 'user'` (a JWT user; service role / system / unknown are never marked)
- `public.is_admin()` (evaluated at write time)
- and one of:
  - **(A) UPDATE, approval fields changed on an own row (before or after):**
    `auth.uid() IN (OLD.created_by, NEW.created_by)` AND
    `ROW(approval_status, approved_by, approved_at, rejected_reason)` OLD IS DISTINCT FROM NEW.
    (Matches the app's `isOwnRow`; fixes gap 1. Supersets the current rule.)
  - **(B) UPDATE, take-over of a decided row:** `NEW.created_by = auth.uid()` AND
    `OLD.created_by IS DISTINCT FROM NEW.created_by` AND `NEW.approval_status <> 'pending'`.
    (Fixes gap 2. A take-over of a still-pending row is not marked: any later decision on it is
    caught by (A).)
  - **(C) INSERT of an own row that does not start as a fresh application:**
    `NEW.created_by = auth.uid()` AND `NEW.transaction_kind IS DISTINCT FROM 'transfer'` AND
    `ROW(approval_status, approved_by, approved_at, rejected_reason) IS DISTINCT FROM
    ROW('pending', NULL, NULL, NULL)`. (Fixes gap 3. Transfers are excluded because they are
    approved at creation by design (#71) and are attributed to the 会計 system user anyway.)

Deletion-only changes (DELETE, or a SOFT_DELETE that touches no approval field / `created_by`) are never marked. A SOFT_DELETE that also changes approval fields on an own row is an UPDATE and is marked by (A).

### Why a DB-side marker, not read-time derivation

- `audit_logs` stores no "was the actor an admin at that moment"; `is_admin()` depends on
  `user_roles` at write time, and roles change. Read-time derivation would either drop the admin
  condition (flagging every 会計 edit) or be wrong after role changes.
- PostgREST cannot compare two columns (`changed_by` vs `new_data->>created_by`) in a filter. Doing
  it at read time needs a new view or RPC with its own RLS story, or fetching everything and
  filtering in JS, which breaks the exact `count` and pagination.
- The marker already exists in the same place for both legacy and trigger rows; extending its
  condition keeps a single, indexable-if-needed equality filter.
- The marker is written in the same transaction as the change, so it cannot be skipped or forged
  through the API (`audit_logs` INSERT/UPDATE are revoked from API roles).

### Known residual (documented, accepted)

- Rows written between 2026-12-04 and this migration are marked only under the old rule (gap
  cases 1-3 are not flagged retroactively). `audit_logs` is append-only, so no backfill. A one-off
  read-only review query is given in §8 for the admin/会計 who does the first review.
- Chain without the final take-over (own pending row reassigned to a member, then approved and left
  attributed to the member) produces no marker: the row is no longer the admin's. Each reassignment
  is still in the history as an ordinary `created_by` change, filterable by 変更者.
- A service-role or `postgres` write is never marked (it is not an admin acting as themselves);
  those rows are already labelled サービス / 不明 by `auditActorDisplay`.
- Subsidy RPC paths that change approval fields on an admin's own row are marked too (e.g. a
  purchase edit that resets approval to `pending`, or confirming a self-created grant income row).
  That is intended: the marker means "an admin changed the approval state of their own row", and
  the highlighted summary shows the before/after status so a reset to 受付中 is quick to dismiss.

## 3. Decision 2: history screen changes

Files: `lib/audit-log-display.ts`, `app/(authenticated)/audit-logs/page.tsx`.

### 3.1 Constants and helpers (`lib/audit-log-display.ts`)

```ts
export const AUDIT_BREAK_GLASS_MARKER = "admin_self_row_correction";
export const AUDIT_FLAG_LABELS = { break_glass: "管理者の自己修正（要確認）" } as const;
```

- `auditLogParamsSchema`: add `flag: optionalParam(z.enum(["break_glass"]))`. Unknown values fail
  parsing → existing "検索条件が不正です" screen. `auditPageHref` already serializes every
  defined param, so paging keeps the filter.
- `isBreakGlassAuditLog(newData: Json): boolean` → `asRecord(newData).break_glass === AUDIT_BREAK_GLASS_MARKER`.
- `isLegacyIntentAuditLog(newData: Json): boolean` → `asRecord(newData).phase === "intent"`.
- `auditApprovalChanges(oldData: Json, newData: Json): AuditFieldChange[]` — the subset of
  `auditChangedFields` whose key is in
  `AUDIT_APPROVAL_FIELD_LABELS = { created_by: "申請者", approval_status: "承認ステータス", approved_by: "承認者", approved_at: "承認日時", rejected_reason: "却下理由" }`,
  in that order. Pure function; the page maps values for display.

### 3.2 Query (`page.tsx`)

After the existing filters:

```ts
if (params.flag === "break_glass") query = query.eq("new_data->>break_glass", AUDIT_BREAK_GLASS_MARKER);
```

No `table_name` constraint is added (the marker only ever appears on `transactions`). No index: the
table is small (one club) and the page already uses `count: "exact"` over the same scan; revisit only
if the page becomes slow.

### 3.3 Filter control

Add to the `FilterForm`, right after 操作:

```tsx
<NativeSelectFilter id="audit-flag" name="flag" label="確認対象" defaultValue={params.flag ?? ""}
  options={[{ value: "break_glass", label: AUDIT_FLAG_LABELS.break_glass }]} />
```

`allLabel` stays "すべて". Add `params.flag` to the `FilterForm` `key` array. A native select is used
(not `CheckboxFilter`, which is a client-controlled component and does not post with the GET form).

### 3.4 Highlight per row

For `const breakGlass = isBreakGlassAuditLog(log.new_data)`:

- `<li>`: add `data-break-glass={breakGlass ? "true" : undefined}` and, when true, classes
  `border-warning-foreground/40 bg-warning/30` (theme tokens from `app/globals.css`; no new colors).
- Header badges: `<Badge variant="warning">要確認：管理者の自己修正</Badge>`; for legacy intent rows
  also `<Badge variant="outline" className="text-xs">実行前の記録</Badge>`.
- Under the record summary, when true, an always-visible block (not inside `<details>`):
  - `<p className="mt-2 text-sm font-medium">管理者が自分の取引の承認内容または申請者を変更しました。内容に問題がないか、他の管理者・会計が確認してください。</p>`
  - a compact list from `auditApprovalChanges`: `{label}: {before} → {after}`. Display mapping:
    `approval_status` via `TRANSACTION_STATUS_DISPLAY[value]?.label` (`lib/status-display.ts`),
    `created_by` / `approved_by` via the existing `actors` map (fallback: `auditValueText`),
    others via `auditValueText`.
- The page description gains one sentence: 「管理者が自分の取引の承認内容を変えた履歴は「確認対象」で絞り込めます。」

## 4. Decision 3: migration — YES

Reason: the identification itself needs no migration, but the marker's write condition must be
widened (gaps 1-3) so the filter is complete. This replaces only a function body: no schema change,
no `lib/database.types.ts` diff, no data rewrite, compatible with the deployed app in both orders
(safe to deploy before or after the app).

**File:** `supabase/migrations/20261218100000_issue72_admin_self_row_break_glass_marker.sql`
(newest on `origin/main` and `origin/develop` on 2026-12-14 is `20261217100000`; re-check
`git ls-tree --name-only origin/develop supabase/migrations/ | tail -1` before merging and bump if
another session added a later one).

**Contents:**

1. Header comment: purpose (#72), that it supersedes the "break-glass audit enforced by the app"
   comment in `guard_transactions_write()` (20261206140000), rollback = re-run the 20261208100000
   function body (prefer roll-forward).
2. `CREATE OR REPLACE FUNCTION private.audit_row_change()` — copy L104-269 of
   `20261208100000_subsidy_pr4_link_foundation.sql` VERBATIM (allowlist incl. `subsidy_item_links`,
   key-name logic, `fiscal_years` system actor, profiles redaction, `actor_label` column), replacing
   only the marker block (L241-254) with:

```sql
  IF TG_TABLE_NAME = 'transactions'
     AND v_actor_kind = 'user'
     AND public.is_admin()
     AND (
       -- (A) approval fields changed on a row the admin owns before or after the change
       (TG_OP = 'UPDATE'
        AND auth.uid() IN ((v_old ->> 'created_by')::uuid, (v_new ->> 'created_by')::uuid)
        AND ROW(v_old -> 'approval_status', v_old -> 'approved_by', v_old -> 'approved_at', v_old -> 'rejected_reason')
          IS DISTINCT FROM ROW(v_new -> 'approval_status', v_new -> 'approved_by', v_new -> 'approved_at', v_new -> 'rejected_reason'))
       -- (B) the admin takes over a row that already carries a decision
       OR (TG_OP = 'UPDATE'
        AND (v_new ->> 'created_by')::uuid = auth.uid()
        AND (v_old ->> 'created_by') IS DISTINCT FROM (v_new ->> 'created_by')
        AND v_new ->> 'approval_status' IS DISTINCT FROM 'pending')
       -- (C) the admin inserts their own row in a decided state (Data API bypass of createTransaction)
       OR (TG_OP = 'INSERT'
        AND (v_new ->> 'created_by')::uuid = auth.uid()
        AND v_new ->> 'transaction_kind' IS DISTINCT FROM 'transfer'
        AND ROW(v_new ->> 'approval_status', v_new ->> 'approved_by', v_new ->> 'approved_at', v_new ->> 'rejected_reason')
          IS DISTINCT FROM ROW('pending'::text, NULL::text, NULL::text, NULL::text))
     ) THEN
    v_new_snapshot := pg_catalog.jsonb_set(
      v_new_snapshot, '{break_glass}', '"admin_self_row_correction"'::jsonb, true
    );
  END IF;
```

   Note: `x IN (a, NULL)` is NULL (not true) when `x` matches neither, so `IF` treats it as false —
   correct for rows with `created_by IS NULL`.
3. `ALTER FUNCTION private.audit_row_change() OWNER TO postgres;`
   `REVOKE ALL ON FUNCTION private.audit_row_change() FROM PUBLIC, anon, authenticated, service_role;`
4. No `CREATE TRIGGER` (existing triggers keep pointing to the replaced function). No change to
   `guard_transactions_write()`.

## 5. Decision 4: tests

### 5.1 pgTAP — new file `supabase/tests/database/admin_self_row_break_glass.test.sql`

Fixtures copied in style from `audit_log_integrity.test.sql` (own UUID prefix, e.g. `ea72....`;
users: admin, 会計, member; general group; fiscal year 2097; active financial account;
transactions created as `postgres` with explicit `fiscal_year_id`). `BEGIN; ... SELECT plan(N); ... finish(); ROLLBACK;`
Assertions run as `SET LOCAL ROLE authenticated` + `request.jwt.claims` like the existing file.
Helper for readability: `pg_temp.break_glass_count(p_record_id text) RETURNS bigint` counting
`audit_logs` rows with `record_id = p_record_id AND new_data ->> 'break_glass' = 'admin_self_row_correction'`
(`audit_logs.record_id` is `text` since `20261204150000_expand_trusted_audit_coverage.sql`; pass
`'<uuid>'` literals or cast `::text`)
(created as `postgres` before switching role; grant EXECUTE to authenticated or call it after
`RESET ROLE`).

| # | Test description (pgTAP message) | Expect |
|---|-------------|--------|
| 1 | `admin can approve own pending row directly (break-glass kept)` | `lives_ok` UPDATE approval_status/approved_by/approved_at on admin-owned pending row |
| 2 | `admin own-row approval is marked once with actor and before/after status` | 1 marked row; `changed_by` = admin; `old_data->>'approval_status' = 'pending'`, `new_data->>'approval_status' = 'approved'` |
| 3 | `admin own-row rejection is marked` | UPDATE to rejected + reason → 1 marked |
| 4 | `admin reassigning a member row to self while approving is marked` | gap 1, new behaviour (red before migration) |
| 5 | `admin taking over an already approved member row is marked` | gap 2 (red before migration) |
| 6 | `admin taking over a pending member row is not marked` | 0 marked |
| 7 | `admin approving another member row is not marked` | 0 marked |
| 8 | `admin content-only edit of own approved row is not marked` | use a FRESH admin-owned row created `approved` as `postgres` (or inspect only the event whose `new_data->>'description'` is the new text); counting all markers on a row self-approved earlier would return 1 |
| 9 | `admin inserting own approved row through the API is marked` | gap 3 INSERT (red before migration) |
| 10 | `admin inserting own pending row is not marked` | 0 marked |
| 11 | `accounting cannot change approval on own row` | `throws_ok` 42501 (guard), no audit row |
| 12 | `accounting approving another member row is not marked` | 0 marked |
| 13 | `service role approval write is never marked` | service JWT whose `sub` = admin id; 0 marked, `actor_kind = 'service'` |
| 14 | `accounting reviewer can filter marked rows through RLS` | as 会計: `count(*) WHERE new_data->>'break_glass' = 'admin_self_row_correction'` = number of marked rows above |
| 15 | `audit failure aborts an admin self-row approval` | `BEFORE INSERT` reject trigger on `audit_logs` (pattern from `audit_log_integrity.test.sql`) → `throws_ok`, row still pending |

Keep the existing 3 assertions in `audit_log_integrity.test.sql` unchanged (they stay valid).

### 5.2 vitest

`tests/lib/audit-log-display.test.ts` (names follow `test_{target}_{condition}_{expected}` intent):

- `auditLogParamsSchema accepts flag=break_glass and treats empty as unset`
- `auditLogParamsSchema rejects an unknown flag value`
- `auditPageHref keeps the flag filter when paging`
- `isBreakGlassAuditLog returns true only for the admin_self_row_correction marker` (marker, other value, missing key, `null`, array)
- `isLegacyIntentAuditLog detects phase intent`
- `auditApprovalChanges returns only changed approval fields in fixed order`

`tests/pages/audit-logs.test.ts`:

- `applies the break-glass filter as a JSON equality on new_data` → filters contain
  `{ method: "eq", args: ["new_data->>break_glass", "admin_self_row_correction"] }` after the actor filter
  (extend the existing "queries a bounded page with all filters" case or add one).
- `does not add the break-glass filter by default`
- `rejects an unknown flag before querying` (`flag: "x"` → 検索条件が不正です, no db calls)
- `highlights marked rows with a review badge and approval summary` → `data-break-glass="true"`,
  `要確認：管理者の自己修正`, `承認ステータス: 受付中 → 承認済`, actor name for `created_by`.
- `does not highlight unmarked rows`
- `labels legacy intent rows as 実行前の記録`
- `renders the 確認対象 filter with the current value selected`

`tests/lib/roles-permissions.test.ts:247` (`lets admins correct any row, including their own (break-glass)`)
stays as is: the permission result does not change.

Optional (not required for the issue): an e2e case in `e2e/transfer-audit-logs.spec.ts` style.

## 6. Decision 5: documentation updates

| File | Change |
|------|--------|
| `lib/roles/permissions.ts` (~L190-195) | Doc comment: 「管理者: 常に可。自分の取引（変更前後どちらかで申請者が自分）の場合も可。DB の監査トリガーが変更履歴に `break_glass: "admin_self_row_correction"` を付け、変更履歴画面の「確認対象」で他の管理者・会計が確認する（#72）。」 |
| `app/actions.ts` L19-20 | Extend: "...recorded by the database row trigger in the mutation transaction and flagged `break_glass` for review on /audit-logs (#72)." |
| `.claude/docs/plans/p1-typed-permissions.md` §10 Clarification | Append an "Amendment (user, 2026-12-14, Issue #72)" paragraph: break-glass kept; marker is written by `private.audit_row_change()` (not the app); own row = `created_by` before or after the change; also marks take-over of a decided row and API INSERT of a decided own row; reviewed via 変更履歴 filter 確認対象; link to this note. Do not rewrite the original text. |
| `.claude/STATE.md` L138 known issues | Replace "admin can self-approve in two logged steps" with "admin self-row approval change is allowed by policy and flagged for review on 変更履歴 (#72)". |
| `docs/manual/business-flows/by-role.md` L240 | Rewrite step 3: the DB trigger records before/after with the marker; the change rolls back if the record fails; the row appears highlighted under 変更履歴 → 確認対象「管理者の自己修正（要確認）」. Under 会計 tasks (L149 「変更履歴を確認する。」) add: 「定期的に「確認対象：管理者の自己修正（要確認）」で絞り込み、管理者が自分の取引の承認内容を変えていないか確認する。」 |
| `docs/manual/business-flows/by-screen.md` §変更履歴 (L327-337) | Add the 確認対象 filter and the highlight to 表示内容. L171 cell: 「可（自分の取引は変更履歴で強調表示・要確認）」. |
| `docs/manual/project-status/features.md` L71 | Fix stale `lib/audit-log.ts` path (deleted) → DB trigger `private.audit_row_change()`; mention the break-glass filter. |

Applied migrations are never edited (CI `scripts/ci/check-migrations.sh` rejects it), so the stale
comment in `20261206140000` is superseded by the header of the new migration.

## 7. Implementation plan (TDD order)

1. Create `supabase/tests/database/admin_self_row_break_glass.test.sql` (§5.1).
   `supabase db reset --local && supabase test db --local` → cases 4, 5, 9 fail (red).
2. Add `supabase/migrations/20261218100000_issue72_admin_self_row_break_glass_marker.sql` (§4).
   `supabase db reset --local && supabase test db --local` → all green, including
   `audit_log_integrity.test.sql`.
3. `supabase db lint --local --fail-on error --level error`; `supabase gen types typescript --local > lib/database.types.ts && git diff --exit-code lib/database.types.ts` (expect no diff).
4. Write vitest cases (§5.2), then implement `lib/audit-log-display.ts` helpers and the page changes (§3).
5. Doc updates (§6).
6. Full gate (§9), self-review diff, commit referencing `#72` (`Closes #72` once released per the repo's release flow).

Files touched:

- `supabase/migrations/20261218100000_issue72_admin_self_row_break_glass_marker.sql` (new)
- `supabase/tests/database/admin_self_row_break_glass.test.sql` (new)
- `lib/audit-log-display.ts`
- `app/(authenticated)/audit-logs/page.tsx`
- `tests/lib/audit-log-display.test.ts`
- `tests/pages/audit-logs.test.ts`
- `lib/roles/permissions.ts` (comment only)
- `app/actions.ts` (comment only)
- `.claude/docs/plans/p1-typed-permissions.md`
- `.claude/STATE.md`
- `docs/manual/business-flows/by-role.md`
- `docs/manual/business-flows/by-screen.md`
- `docs/manual/project-status/features.md`

## 8. One-off review query for pre-migration history (read-only, run by a human)

Rows from before the migration that fall under the new conditions (A gap 1 / B) but carry no marker:

```sql
SELECT id, changed_at, changed_by, record_id,
       old_data ->> 'created_by' AS old_created_by, new_data ->> 'created_by' AS new_created_by,
       old_data ->> 'approval_status' AS old_status, new_data ->> 'approval_status' AS new_status
FROM public.audit_logs
WHERE table_name = 'transactions' AND source = 'db_trigger' AND actor_kind = 'user'
  AND NOT (new_data ? 'break_glass')
  AND (new_data ->> 'created_by')::uuid = changed_by
  AND (old_data ->> 'created_by') IS DISTINCT FROM (new_data ->> 'created_by')
ORDER BY changed_at DESC;
```

(Whether `changed_by` was an admin then must be judged by a human; this is why the live filter uses
the write-time marker.) Do not run against production without the user's go-ahead.

## 9. Validation commands

```bash
npm run lint
npm run typecheck
npm run test:coverage            # or: npx vitest run tests/lib/audit-log-display.test.ts tests/pages/audit-logs.test.ts
npm run build
supabase db reset --local
supabase db lint --local --fail-on error --level error
supabase test db --local
supabase gen types typescript --local > lib/database.types.ts && git diff --stat --exit-code lib/database.types.ts
scripts/ci/check-migrations.sh origin/develop
```

(Mirrors `.github/workflows/ci.yml` jobs app / db; e2e is optional locally: `npm run e2e`.)

## 10. Review

Codex (read-only, 2026-12-14) reviewed this note: marker SQL sound (nullable ownership, matching ROW types,
`created_by` is uuid so no malformed cast), no RPC noise beyond the intended own-row resets/confirmations
(`create_transfer` / `update_transfer` leave ownership and approval unchanged), PostgREST JSON filter verified
to serialize as `new_data->>break_glass=eq.admin_self_row_correction`. Its fixes (text `record_id`,
fixture isolation for case 8, soft-delete wording) are applied above. SQL not executed yet.

`.claude/docs/DESIGN.md` has no audit / break-glass section, so it is not changed.

## 11. Risks

- Function copy drift: the migration must copy the 20261208100000 body verbatim except the marker
  block. A wrong copy silently changes auditing for 11 tables. Mitigation: diff the new body against
  L104-269 of the source (`diff <(sed -n 104,269p ...) <(sed -n ... new.sql)`) — only the marker block
  may differ; the full pgTAP suite (audit_log_expansion / integrity / visibility) covers the rest.
- More rows flagged than before (RPC approval resets on own rows, take-overs). Acceptable: the flag
  is a review queue, not an alarm; the inline summary makes benign cases quick to dismiss.
- Migration ordering vs. parallel sessions: re-check the newest migration on `develop` before merge.
