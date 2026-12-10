# Issue #68 — Keep the Auth login email in sync with a corrected student number

Status: design ready for implementation (no migration, no pgTAP/E2E required).
Scope owner: `updateMember` in `app/(authenticated)/members/manage/actions.ts`.

## 1. Problem (verified)

- Login derives the email from the typed student number:
  `app/login/actions.ts:45` → `deriveEmail(normalizedStudentNumber, true)`
  (`lib/account.ts:40-43`, `<n>@ed.tus.ac.jp`).
- `updateMember` (`actions.ts:216-304`) commits profile + roles through the
  `update_member` RPC (`actions.ts:269-284`), then calls
  `admin.auth.admin.updateUserById(userId, { user_metadata })` only
  (`actions.ts:287-293`). The Auth `email` is never touched, so after a student
  number correction the member can only log in with the **old** number.

## 2. Facts that shape the design (evidence)

| # | Fact | Evidence |
|---|------|----------|
| F1 | **GoTrue's admin update does NOT return `email_exists` for a duplicate email.** `adminUserUpdate` has no duplicate check; the `auth.users` unique index fires and the API answers HTTP 500. supabase-js surfaces `AuthRetryableFetchError`, `status: 500`, `code: undefined`, `message: "Error updating user"`. `createUser` with a duplicate *does* return `422 email_exists`. | Local probe against `supabase/gotrue:v2.197.0` + `@supabase/supabase-js@2.120.0` (throwaway users, deleted afterwards). Raw body: `{"code":"23505","message":"duplicate key value violates unique constraint \"users_email_partial_key\""}`. Upstream `internal/api/admin.go` `adminUserUpdate` (only `adminUserCreate` returns `ErrorCodeEmailExists`). |
| F2 | Admin email change with `email_confirm: true` applies immediately: no confirmation mail, `new_email` stays null, `email_confirmed_at` set. Old email login → 400, new email login → 200. | Same probe. Upstream: `adminUserUpdate` sends no mail; `double_confirm_changes` (`supabase/config.toml:178`) only governs user-initiated changes. |
| F3 | Admin email change does **not** revoke sessions; an existing refresh token keeps working and the refreshed user carries the new email. It clears pending recovery/confirmation tokens. | Probe ("refresh after change 200, new email"); upstream `ClearAllPendingTokens` in `adminUserUpdate`. |
| F4 | If `email_confirm` is omitted, GoTrue writes `email_verified: false` into the email identity (`UpdateIdentityData(... "email_verified": params.EmailConfirm)`). Always send `email_confirm: true`, including on revert. | Upstream `admin.go` `adminUserUpdate`. |
| F5 | `profiles.student_number` is `UNIQUE` (nullable since 2026-03). Uniqueness covers soft-deleted rows. `update_member` hitting it raises SQLSTATE `23505`, which today falls through to `"ロールの更新に失敗しました"` (`actions.ts:283`). | `supabase/migrations/00000000000000_initial_schema.sql:62`, `20260322130000_relax_profiles_constraints.sql:5`, `20261204160000_authenticated_privileged_mutations.sql:89-185`. |
| F6 | No trigger on `auth.users` syncs email/metadata into `profiles`; the only `auth.users` reads in migrations are `initialize_member`'s provisioning binding and an existence check. | `grep auth.users supabase/migrations` → `20261204160000:48`, `20261204170000:256`. |
| F7 | `profiles` UPDATEs are audit-logged by a trigger, operator-attributed, with `changed_columns` (the student number *value* is not stored in the snapshot). Any compensating profile write would add a second, visible audit row. | `20261204150000_expand_trusted_audit_coverage.sql:105-140`. |
| F8 | Readers of email/metadata: `extractStudentNumberFromUser` (`lib/account.ts:45-59`, metadata first, then email) feeds `AuthContext.studentNumber` (`lib/auth/context.ts:47`) and the "not the initial password" check (`app/(authenticated)/settings/actions.ts:44`). Sidebar/settings read `user_metadata.name` only as a fallback. | grep. |
| F9 | Temp-password token hook (Issue #98) reads only `claims.app_metadata`; unaffected by email changes. | `20261204120000_temp_password_gate.sql:4-43`. |
| F10 | Banned (soft-deleted) users keep their Auth email, and their profile keeps its student number → both namespaces still reserve that number. | `deleteMember` bans, never deletes (`actions.ts:406-415`). |
| F11 | Only `addMember` creates student accounts and always uses the campus domain (`actions.ts:135,142`). Non-student accounts exist: the seeded accounting system user `accounting-system@example.invalid` with a `profiles` row and NULL student number (`supabase/seed.sql:54-93`). | grep / seed. |

F1 means the issue's suggested "on `email_exists` return the addMember message"
cannot be the primary mechanism: a duplicate is indistinguishable from any other
5xx on update. Duplicates must be caught **before** the Auth write.

## 3. Decision: ordering and rollback

### Options considered

- **(a) Auth email first, RPC second, revert Auth email if the RPC fails.**
- **(b) RPC first, Auth email second, compensate by re-running `update_member` with the old profile + role snapshot.**
- **(c) Pre-checks only, keep the current RPC-first order, no rollback ("saved but sync failed, save again").**

### Recommendation: (a) + the pre-checks of (c)

Why not (b):
1. The compensation must restore roles as well as profile fields, through the
   operator JWT, so it re-runs the RPC's permission checks. When an admin edits
   **their own** record and drops their own admin/management role, the
   compensating call is rejected (`42501`) — the revert is impossible exactly
   when it matters (`update_member` permission block, migration `20261204160000:123-160`).
2. It writes a second audit row per table (F7): history shows a change and an
   undo for an edit the operator was told failed.
3. A concurrent edit between commit and compensation is silently overwritten
   (lost update); the compensation itself can fail, leaving the same split state
   it tried to avoid.

Why not (c) alone: an Auth-only collision (an Auth user holding the target email
without a matching profile — e.g. an account already drifted by this bug, or an
orphan from a failed `addMember` rollback) is undetectable by a profile
pre-check. With RPC-first the DB then says the new number while login still
needs the old one, and "save again" never succeeds — a loop the operator cannot
diagnose.

Why (a): the Auth email is written only by this action, so restoring it is a
single idempotent admin call with no audit noise, no role side effects, and no
permission re-check. If the Auth write fails, nothing has been written anywhere.
The pre-checks make RPC failure after a successful Auth write a race-only path,
so the revert window is rare and short (milliseconds to seconds).

Accepted cost of (a): the identity write precedes the RPC's lock-protected
authorization. Mitigations: the TS layer has already enforced
`verifyManageMembersPermission` + `planRoleSync` (`actions.ts:236-266`), the
target's liveness is pre-checked, and every RPC rejection triggers the revert.
The password is unchanged, so the transient state grants nobody access.

### No-split guarantee per branch

Every failure leaves the member able to log in with **one** of the two numbers
(never locked out), and every split state is repaired by re-saving, because the
email sync is desired-state (Section 4), not change-triggered.

## 4. Decision: detecting "student number changed"

Compare the target's **current Auth email** with `deriveEmail(newNumber, true)`;
do not compare old vs new profile values.

- Source of the current value: `admin.auth.admin.getUserById(userId)` — Auth is
  what login actually uses (F8). `profiles.student_number` is the value being
  overwritten, and `user_metadata.student_number` is a mirror that can be stale
  (it is written after the RPC and may fail, `actions.ts:294-299`).
- Desired-state sync heals members already broken by this bug: saving a drifted
  member unchanged rewrites the email. It also makes every split state from
  Section 3 repairable by "open the dialog and save".

Rule, as a pure function in `lib/account.ts`:

```ts
const STUDENT_ACCOUNT_EMAIL = /^\d{7}@(ed\.tus\.ac\.jp|no-mail\.local)$/i;

export type LoginEmailSync =
  | { change: false }
  | { change: true; email: string };

export function planLoginEmailSync(
  currentEmail: string | null | undefined,
  studentNumber: string,
): LoginEmailSync {
  const target = deriveEmail(studentNumber, true);
  if (!currentEmail) return { change: false };                       // no email identity: leave alone
  if (currentEmail.toLowerCase() === target) return { change: false };
  if (!STUDENT_ACCOUNT_EMAIL.test(currentEmail)) return { change: false }; // non-student/system account
  return { change: true, email: target };
}
```

- `@no-mail.local` accounts are rewritten to the campus email: login only ever
  tries the campus domain (`app/login/actions.ts:45`), so such accounts cannot
  log in today and the rewrite fixes them.
- Accounts whose email is not a student-number email (F11, e.g.
  `accounting-system@example.invalid`) are never rewritten; only profile +
  metadata change, as today. (See "Decisions needing the user", D1.)
- Comparison is case-insensitive; the revert uses the email exactly as read.

## 5. Specified behaviour of `updateMember`

Insert the new steps after the role plan (`actions.ts:266`), so the existing
role-rejection paths still make no Auth or lookup calls beyond today's.

```
0. (existing) validate, resolveAuthWithRoles, verifyManageMembersPermission,
   fetch roles, planRoleSync.
1. Pre-check target profile (service role):
   profiles.select("id, deleted_at").eq("id", userId).maybeSingle()
     error            -> ROLE_LOOKUP_ERROR   (no writes)
     null / deleted   -> MEMBER_NOT_FOUND_ERROR (no writes)
2. Pre-check number availability (service role, sees soft-deleted rows):
   profiles.select("id").eq("student_number", n).neq("id", userId).limit(1)
     error            -> ROLE_LOOKUP_ERROR
     any row          -> STUDENT_NUMBER_TAKEN_ERROR (no writes)
3. Read Auth email: admin.auth.admin.getUserById(userId)
     error / no user / throw -> ROLE_LOOKUP_ERROR (no writes)
   sync = planLoginEmailSync(user.email, n)
4. If sync.change: updateUserById(userId, { email: sync.email, email_confirm: true })
   (wrapped in try/catch like deleteMember, actions.ts:409-415)
     error.code === "email_exists" -> STUDENT_NUMBER_TAKEN_ERROR (no writes)
     any other error / throw       -> LOGIN_EMAIL_UPDATE_ERROR  (no DB writes)
5. (existing) update_member RPC.
   On error or updatedUserId !== userId:
     mapped = P0002 -> MEMBER_NOT_FOUND_ERROR
              42501 -> PROTECTED_ROLE_ERROR
              23505 -> STUDENT_NUMBER_TAKEN_ERROR        (new mapping)
              else  -> "ロールの更新に失敗しました"
     if sync.change: revert = updateUserById(userId, { email: currentEmail, email_confirm: true })
        revert ok      -> return mapped
        revert failed  -> console.error("[updateMember] Auth email revert failed", { userId, error })
                          return LOGIN_EMAIL_REVERT_ERROR
     else -> return mapped
6. (existing, unchanged) user_metadata sync; failure keeps the existing
   "部員情報は保存されましたが…" message. The email is NOT reverted here:
   DB and login are already consistent.
7. (existing) revalidatePath x2, { success: true } as const.
```

Keep the forward email write separate from the metadata write (step 6): the
revert then only has to restore one field, and the existing metadata-failure
behaviour and its test stay intact.

### User-facing messages (constants at the top of `actions.ts`)

| Constant | Text | Branch |
|----------|------|--------|
| `STUDENT_NUMBER_TAKEN_ERROR` (new; also replace the literal at `actions.ts:178`) | `この学籍番号はすでに登録されています` | step 2 hit, step 4 `email_exists`, RPC `23505` |
| `LOGIN_EMAIL_UPDATE_ERROR` (new) | `ログイン情報の更新に失敗したため、部員情報は変更していません。学籍番号が他のアカウントで使われていないか確認し、時間をおいて再試行してください` | step 4 other error / throw (covers the F1 duplicate case honestly) |
| `LOGIN_EMAIL_REVERT_ERROR` (new) | `部員情報は変更されていませんが、ログイン情報を元に戻せませんでした。編集画面を開き直し、そのまま保存して同期してください` | step 5 revert failed (re-opening loads the DB values; saving them syncs the email back) |
| `MEMBER_NOT_FOUND_ERROR` (existing) | unchanged | step 1, RPC P0002 |
| `ROLE_LOOKUP_ERROR` (existing, generic text) | `操作に失敗しました。しばらくしてから再試行してください。` | steps 1-3 read failures |
| existing metadata message | unchanged | step 6 |

Logging follows the file's convention (`console.error("[updateMember] …", …)`).
Log `userId` and the error object; do **not** log email addresses or student
numbers (security rule: no sensitive data in logs). Never return the Auth email
to the client.

### Helper split (coding principles: single responsibility, early return)

- `lib/account.ts`: `planLoginEmailSync` (pure, unit-tested).
- `actions.ts` private helpers:
  - `checkUpdateTarget(admin, userId, studentNumber): Promise<{ ok: true } | { ok: false; error: string }>` — steps 1-2.
  - `fetchAuthEmail(admin, userId): Promise<{ ok: true; email: string | null } | { ok: false }>` — step 3.
  - `setLoginEmail(admin, userId, email): Promise<{ error: unknown } | null>` — try/catch wrapper used by step 4 and the revert.
  - `mapUpdateMemberRpcError(error): string` — step 5 mapping.
- `updateMember` stays a linear sequence of early returns.

## 6. Side effects checked

- **DB triggers on `auth.users`**: none sync into `profiles` (F6). No migration.
- **`extractStudentNumberFromUser` / `AuthContext.studentNumber`**: prefer
  metadata; step 6 updates metadata with the new number. If step 6 fails, the
  stale metadata is repaired by the re-save the message already asks for.
- **Temp-password hook (#98)**: reads `app_metadata` only (F9). Unaffected.
- **Initial password**: a member still on the initial password keeps
  `yyrc<old number>`; after the change they log in with the new number and the
  old-derived password. `isInitialPassword` will then compare against the new
  number. Not changed by this issue (D3).
- **Sessions of the edited user**: kept (F3). The access-token `email` claim
  updates on the next refresh. No code depends on the JWT email claim.
- **Admin editing their own record**: allowed; their session survives (F3); next
  login uses the new number. Revert path does not depend on the actor's roles,
  unlike option (b).
- **Audit logging**: the existing `profiles` UPDATE audit row (operator-attributed,
  `changed_columns` includes `student_number`) records the change. The Auth email
  change is recorded only in GoTrue's own audit log. A reverted attempt leaves no
  app audit row, which is correct because nothing was committed.
- **`profiles.student_number` UNIQUE**: used as the pre-check source and as the
  authoritative race guard (`23505`). Soft-deleted members keep reserving their
  number in both namespaces (F10), so the two checks agree.
- **Local GoTrue with `email_confirm: true`**: no mail, immediate effect (F2).
  `enable_confirmations = false` locally (`supabase/config.toml:180`), but the
  explicit `email_confirm: true` makes behaviour independent of that setting.
- **Rate limiting**: `loginAccountRateLimiter` is keyed by the typed number; a
  renumbered member starts with a fresh bucket. Harmless.
- **Concurrency**: two operators renumbering the same member at once can leave
  Auth and DB on different numbers (last Auth write vs last RPC). The member can
  still log in with one of them, and a single re-save repairs it. Accepted.

## 7. Test plan

Existing coverage: `tests/actions/members-update-member.test.ts` (the only
test file importing `updateMember`). Auth admin is mocked by
`tests/helpers/supabase-mock.ts:90-94` (`createUser`, `updateUserById`,
`deleteUser` only). Add `getUserById` the way
`tests/actions/settings-update-password.test.ts:46-47` does
(`Object.assign(adminDb.authAdmin, { getUserById })`) in this file's
`beforeEach`, rather than changing the shared helper.

### Fixture changes (keep all existing tests green without edits)

- `let authEmail: string | null = \`${BASE_DATA.student_number}@ed.tus.ac.jp\``
  (default = no email change, so existing assertions such as
  `updateUserById` called twice in the metadata-retry test at lines 426-454 hold).
- `getUserById = vi.fn(async () => ({ data: { user: { id: TARGET_ID, email: authEmail } }, error: null }))`.
- `resolveQuery` for `profiles` selects:
  - `eqValue(call, "student_number") !== undefined` → `{ data: takenBy ? [{ id: OTHER_ID }] : [] }`
  - otherwise → `{ data: targetProfile }`, default `{ id: TARGET_ID, deleted_at: null }`
    (replace the current `{ id, name }` stub at line 121; no other test reads it).
- Use an `events: string[]` recorder via `mockImplementation` where order matters
  (pattern at lines 525-539).

### New cases — `describe("updateMember login email sync (Issue #68)")`

1. Number changed → `updateUserById` 1st call `(TARGET_ID, { email: "4623046@ed.tus.ac.jp", email_confirm: true })`, order `["email", "rpc", "metadata"]`, result `{ success: true }`, metadata call carries the new `student_number`.
2. Number unchanged → exactly one `updateUserById` call, payload has no `email` key.
3. Drifted account (profile already new, Auth email old, saved unchanged) → email rewritten.
4. `@no-mail.local` email → rewritten to campus email.
5. Non-student email (`accounting-system@example.invalid`) → no email write, metadata only, success.
6. Case-insensitive match (`4623045@ED.TUS.AC.JP`) → no email write.
7. Number held by another profile (pre-check) → `STUDENT_NUMBER_TAKEN_ERROR`; no `rpc`, no `updateUserById`.
8. Target profile missing / `deleted_at` set → `MEMBER_NOT_FOUND_ERROR`; no `rpc`, no `updateUserById`.
9. Profile pre-check query error → `ROLE_LOOKUP_ERROR`; no writes.
10. `getUserById` returns error / throws → `ROLE_LOOKUP_ERROR`; no writes.
11. Email update returns `{ code: "email_exists", status: 422 }` → `STUDENT_NUMBER_TAKEN_ERROR`; `rpc` not called; one `updateUserById` call.
12. Email update returns `{ status: 500, code: undefined, message: "Error updating user" }` (real F1 shape) → `LOGIN_EMAIL_UPDATE_ERROR`; `rpc` not called.
13. Email update rejects (`mockRejectedValueOnce`) → `LOGIN_EMAIL_UPDATE_ERROR`; `rpc` not called.
14. `it.each` RPC failure after email change — `P0002` → `MEMBER_NOT_FOUND_ERROR`, `42501` → `PROTECTED_ROLE_ERROR`, `23505` → `STUDENT_NUMBER_TAKEN_ERROR`, other → `"ロールの更新に失敗しました"`: 2nd `updateUserById` call is `(TARGET_ID, { email: <original authEmail>, email_confirm: true })`; no metadata call.
15. RPC returns `{ data: null, error: null }` after email change → revert issued.
16. RPC failure + revert failure → `LOGIN_EMAIL_REVERT_ERROR`; `console.error` called; exactly two `updateUserById` calls.
17. RPC `23505` without email change → `STUDENT_NUMBER_TAKEN_ERROR`; no revert call.
18. Email + RPC succeed, metadata fails → existing "保存されましたが…" message; no revert call (2 calls total: email, metadata).
19. Logging hygiene: across cases 12/16, no `console.error` argument contains `"@ed.tus.ac.jp"`.

`tests/lib/account.test.ts`: unit tests for `planLoginEmailSync` (same email,
different number, uppercase, `no-mail.local`, non-student, null/empty email).

`tests/actions/members-add-member.test.ts` already asserts the
`email_exists` message; it must stay green after the literal becomes a constant.

### pgTAP / E2E

- pgTAP: not required (no SQL change). Optional, cheap hardening: one
  `throws_ok` in `supabase/tests/database/privileged_mutation_rpcs.test.sql`
  asserting `update_member` with another member's number raises `23505`, since
  the Action now maps that code.
- E2E: not required. The "new number logs in, old does not" behaviour of
  GoTrue was verified directly (F2); the Action test proves the call contract.

## 8. Migration

None. No schema, RPC, trigger, or grant change. `lib/database.types.ts`
unchanged.

## 9. Files to change

- `app/(authenticated)/members/manage/actions.ts` — steps 1-5, new constants,
  helpers, `23505` mapping, `addMember` literal → constant.
- `lib/account.ts` — `planLoginEmailSync` + `LoginEmailSync` type.
- `tests/actions/members-update-member.test.ts` — fixtures + cases 1-19.
- `tests/lib/account.test.ts` — `planLoginEmailSync` unit tests.

Not touched: `app/login/actions.ts`, `edit-member-dialog.tsx` (it already
toasts `res.error`, `edit-member-dialog.tsx:83-87`), migrations, shared mock
helper.

## 10. Acceptance checks

```bash
npm test -- tests/actions/members-update-member.test.ts tests/actions/members-add-member.test.ts tests/lib/account.test.ts
npm test
npm run typecheck
npm run lint
```

## 11. Risks

- **Hosted GoTrue may differ from local v2.197.0** on duplicate-email errors.
  Mitigated: pre-check catches profile collisions; `email_exists` and any other
  error are both handled; neither path writes the DB.
- **Revert failure** leaves Auth on the new number and the DB on the old one;
  the member can log in with the new number. The message tells the operator how
  to repair; desired-state sync makes the repair a plain save.
- **Existing drifted accounts in production** (renumbered before this fix) keep
  failing until re-saved; an Auth-only collision blocks renumbering another
  member onto the drifted account's old number with `LOGIN_EMAIL_UPDATE_ERROR`
  (D2).
- **Identity write before the RPC's authoritative check**: bounded by the TS
  permission checks and the revert; no credential change.

## Decisions needing the user

- **D1. Non-student accounts.** Should accounts whose Auth email is not
  `<7 digits>@ed.tus.ac.jp|no-mail.local` (e.g. the accounting system user) be
  left alone when edited? Recommendation: **yes, leave their email unchanged**
  (rewriting a system account's identity is surprising and gains nothing; it has
  no password).
- **D2. Repair of already-drifted production accounts.** Recommendation: after
  release, run a read-only check in production
  (`SELECT p.id FROM public.profiles p JOIN auth.users u ON u.id = p.id
  WHERE p.student_number IS NOT NULL
  AND lower(u.email) <> p.student_number || '@ed.tus.ac.jp';`) and have an admin
  re-save each hit in the member editor. Needs your OK because it reads
  production data.
- **D3. Initial password after renumbering.** A member still on the initial
  password keeps `yyrc<old number>`. Recommendation: **no change in this issue**
  (the temp-password expiry already forces a change; reissue via
  `resetPasswordMember` if needed).
- **D4. Who may renumber protected-role holders.** Non-admin managers can
  already edit an admin's profile fields; now that changes the admin's login
  ID (no access is gained — password unchanged). Recommendation: **keep current
  permissions** in this issue; open a follow-up if you want admin-only
  renumbering of protected targets.
- **D5. Success message.** Optionally tell the operator "次回から新しい学籍番号で
  ログインしてください" when the email changed. Recommendation: **not in this
  issue** (keeps the return shape and dialog untouched).
