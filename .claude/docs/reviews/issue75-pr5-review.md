# Issue #75 PR5 (Sentry) — read-only review

- Branch: `feat/issue-75-pr5-sentry` (worktree `/home/yuulis/musenken-finance-app-issue-75-pr5`), commits 4e89436, 5ee0c05, b8f8c47 vs base eb6f3ac (50 files).
- Reviewer: general-purpose-opus, 2026-12-13. Read-only; evidence from the diff and from the installed `node_modules/@sentry/*` 11.27.0 sources.
- Checks run in the worktree: `npx vitest run` 110 files / 1814 tests pass; `npx tsc --noEmit` exit 0; `npx eslint` clean. No build, no server, no Playwright.

## Verdict

**Fix first (one must-fix, small).** The architecture matches the plan (allowlist `beforeSend`, DSN-gated init, CSP from the DSN, no tunnel, no upload without a token), and most of the site conversion is careful. But the allowlist keeps `breadcrumb.message`, and in this SDK version the message carries the same content that dropping `breadcrumb.data` was meant to remove: console arguments and the clicked DOM element's `title`/`aria-label`. This app sets `title={item.applicant_name}` (a Japanese person name) and logs `JSON.stringify(dbError)` (PostgREST `details` = row values), so PII can reach Sentry with only e-mail/7-digit masking. The fix is a few lines plus tests. The should-fix items can land in the same PR or a follow-up before the DSN is set.

## Must-fix

### M1. Breadcrumb `message` leaks console arguments and DOM attribute values (PII)

- `lib/sentry-options.ts:121-131` (`scrubBreadcrumb`) keeps `message`. It masks only e-mails and `\b\d{7}\b`.
- Console breadcrumbs: `@sentry/core` `addConsoleBreadcrumb` sets `message: formatConsoleArgs(args)` (`core/build/cjs/index.js:2760-2783`). `formatConsoleArgs` falls back to `safeJoin` (no global `util` in Node or browser). `safeJoin` emits strings verbatim and Errors as `Name: message` (`chunks/cacheOrigin.js:998-1008`). Plain objects become `[object Object]`, so those are safe. But **string** arguments are copied as-is:
  - `app/(authenticated)/subsidies/manage/actions.ts:223` and `:275`, and `app/(authenticated)/subsidies/actions.ts:339-342`: `console.error("…", JSON.stringify(error, null, 2))`. These are immediately followed by `captureError(...)`, so the breadcrumb lands in the same event. PostgREST `details` carries row values (`Failing row contains (…)` for 23514, `Key (col)=(value)` for 23505). That contradicts the PR's own guarantee in `lib/report-error.ts:16-18` and `docs/manual/operations/monitoring.md` ("`details` と `hint` は送らない").
- UI breadcrumbs: `breadcrumbsIntegration` records every click and every keypress target. Its message comes from `htmlTreeAsString` (`browser-utils/build/cjs/htmlTreeAsString.js:85-95`), which **always** appends `aria-label`, `type`, `name`, `title` and `alt` for the target and up to 4 ancestors. Concrete cases in this app:
  - `app/(authenticated)/subsidies/manage/_components/manage-desktop-table.tsx:136`: `title={item.applicant_name}` → `div.text-sm…[title="山田太郎"]`.
  - `…/manage-desktop-table.tsx:242` `aria-label={`詳細（${item.name}）`}`, `components/applications-table.tsx:267` `title={tx.description}`, `components/ledger/ledger-desktop-table.tsx:201,299` (description, remarks), `components/subsidy/conversion-preview-dialog.tsx:125`.
  - Any later client error event (error boundary, unhandled rejection) carries up to 100 such breadcrumbs.
- Masking cannot fix this. Names, item names and free-text remarks have no pattern to mask.
- **Fix** (pick one; (a) is the smallest):
  - (a) In `scrubBreadcrumb`, drop `message` entirely and keep only `type`, `category`, `level` and `timestamp`. The sequence of categories (`navigation`, `fetch`, `ui.click`, `console`) still helps debugging. The exception itself still carries the error message.
  - (b) Make `beforeBreadcrumb` return `null` for `category === "console"` and for `category` starting with `ui.`, and drop `message` for the rest. This needs the type changed to `Breadcrumb | null`.
  - Add tests: a console breadcrumb whose message contains `{"details":"Failing row contains (… 山田 …)"}` and a `ui.click` breadcrumb with `[title="山田太郎"]` must come out with no message (or be dropped), both through `scrubBreadcrumb` and through `scrubEvent` (event.breadcrumbs).
  - Update monitoring.md to state that breadcrumbs keep only their kind and time.

## Should-fix

### S1. Duplicate events from error boundaries for server-side errors (quota)

- `app/error.tsx:15`, `app/global-error.tsx:27`, and the 6 segment `error.tsx` files call `reportError(error, …)` unconditionally.
- An error thrown during server rendering is already captured on the server. `captureRequestError` runs, and `wrapServerComponentWithSentry` (auto-instrumented; the second capture of the same Error object is skipped by `__sentry_captured__`). It then reaches the client boundary as a masked `Error` with `digest` ("An error occurred in the Server Components render…"). The client capture is therefore a second event: no information, but 1 extra quota unit per error page view. The SDK has no digest filter (`nextjs/build/cjs/common/nextNavigationErrorUtils.js` only handles navigation digests).
- **Fix:** `if (!error.digest) reportError(error, ctx); else console.error(\`[${ctx}]\`, error);` (keep the log). Client-only render errors have no digest, so they are still captured. Add a small test.

### S2. Quota burn during a DB/Supabase outage

- In an outage, one page view can emit several events. `lib/roles/access.ts` runs per request, `lib/ledger-data.ts` reports 4-5 parallel reads separately, `lib/rate-limit.ts:41` fires per rate-limited request, and S1 adds the boundary duplicate. `dedupeIntegration` only drops an event identical to the *previous* one, and interleaved contexts defeat it. A one-hour incident with a few dozen active members can plausibly consume a large part of the 5k monthly quota. After that, real errors are dropped until the next period. This costs nothing (no card) and leaks nothing, hence should, not must.
- **Fix (cheap, recommended):**
  1. S1.
  2. In S8, set a per-DSN rate limit (Sentry → Settings → Client Keys → Rate Limits, e.g. 60 events/hour). Confirm spike protection is on, and that both are available on the Developer plan (unverified).
  3. Optional code: a per-instance throttle in `beforeSend` keyed by `tags.error_context` (or `exception.type + value`), for example at most 1 event per key per 60 s. The tag already exists, so this is ~15 lines plus tests.
- Related: any visitor (even on `/login`) receives the public DSN and can post events directly. This is inherent to no-tunnel and was accepted in the plan. The key rate limit is the only control, so document it in S8.

### S3. `tracesSampleRate: 0` does not mean "tracing off"

- `hasSpansEnabled` returns true whenever `tracesSampleRate != null` (`core chunks/cacheOrigin.js:3429-3433`). As a result:
  - Node loads the tracing integrations (`node/build/cjs/index.js:3270-3271`).
  - The Next client adds `browserTracingIntegration` (`nextjs/build/cjs/client/index.js:74`), which ships its code in the client bundle and creates unsampled spans.
  - `sentry-trace`/`baggage` propagate to same-origin requests in the browser (`browser/.../tracing/request.js:115-133`; cross-origin Supabase is **not** affected, so there is no CORS risk). On the server they propagate to all outgoing fetches (Supabase), which is harmless server-to-server.
- The build also enabled `experimental.clientTraceMetadata` (build log), and the HTML may carry `sentry-trace`/`baggage` meta tags.
- This is not a leak: baggage holds the public key, environment, release and trace id. It does conflict with the user decision "errors only" and costs bundle size.
- **Fix:** remove `tracesSampleRate`, or keep it and add `bundleSizeOptimizations: { excludeTracing: true, excludeDebugStatements: true }` to `withSentryConfig`. Either way, add `tracePropagationTargets: []`. Update the test that asserts `tracesSampleRate === 0` and the spec line.

### S4. Browser sessions are sent on every page load

- `browserSessionIntegration` is in the browser defaults (`browser/build/npm/cjs/dev/sdk.js:18-34`). With a DSN, every page load sends a session envelope to sentry.io. These sessions are not error events and do not pass through `beforeSend`. They hold no PII with `sendDefaultPii: false`, but they fall outside "errors only" and are not listed in monitoring.md's "送るもの".
- **Fix:** `integrations: (defaults) => defaults.filter((i) => i.name !== "BrowserSession")` in the client options, or document it as sent.

### S5. Expected outcomes reported as errors (noise)

- `app/(authenticated)/members/manage/actions.ts:500`: `reportError(retireError, …)` runs **before** the `P0002` / `42501` checks on lines 501-502. Those codes are mapped user-facing outcomes (not found / protected role) and should only be logged. Make it like the KEEP sites: log first, then `captureError` only for the fallthrough.
- `members/manage/actions.ts` around line 291, `addMember Member initialization error`: reported before the `P0002` branch. Check whether P0002 is an expected outcome there; if so, treat it the same way.

### S6. Silent catch sites named in the plan are not reported

- The plan names `app/receipt-upload-actions.ts:79` as the motivating example. Its `catch {}` blocks (`:85`, `:135`) and the `if (error || !data?.token)` path have no `console.error`, so the console-error sweep never reached them. Storage outages during receipt upload are invisible in both logs and Sentry. The same applies to `app/(authenticated)/subsidies/conversion-actions.ts:80` and `correction-actions.ts:30`.
- **Fix:** `reportError(error, "receipt upload sign")` and similar. Leave the inner best-effort cleanup catch (`:128`) silent. This can be a follow-up if the PR should stay at "console.error sites only", but then say so in the PR description and the docs.

### S7. Docs accuracy

- monitoring.md "DB のエラーは、`message` と `code` だけを送り…": false until M1 is fixed. The masking bullet should also say that names and free text are **not** masked, which is why breadcrumb messages are dropped.
- "DSN が無いときは…アプリ・テスト・ビルドは今までと同じに動く": behaviour is the same, but the build is not. `withSentryConfig` still wraps server components and route handlers, adds `serverExternalPackages` and `clientTraceMetadata`, and ships the SDK in the client bundle. Suggest "Sentry への送信は起きない（SDK は無効）". "今までと同じに動く" is fine for app behaviour; drop "ビルド".
- "送るもの … リクエストの URL のパス": server events from `onRequestError` carry no `request.url` (`captureRequestError` sets only headers and method), and `contexts.nextjs` is dropped. Server events locate the route only through `transaction` ("POST /admin/monitoring") and the `error_context` tag. Wording: "ブラウザのエラーは URL のパス、サーバーのエラーはルート名".
- The sessions point (S4), if they are kept.
- README.md row/paragraph: "Sentry は、DSN を設定するまで、アプリのエラーの通知も来ない。" has a subject mismatch. Suggest "DSN を設定するまでは、Sentry からアプリのエラーの通知は来ない。"
- "管理者以外には「アクセス権限がありません」と表示": a tier 7 account is redirected to `/` instead. Minor; add "（tier 7 はトップへ戻す）" or leave as is.

## Nits

- `lib/report-error.ts` log format changed from `"[upsertBudget] Fiscal year fetch error:"` to `"[upsertBudget Fiscal year fetch error]"`. A prefix search `[upsertBudget` still matches. Mention it in the PR so nobody relies on the old exact strings in Vercel log searches.
- `ignoreErrors`: consider `denyUrls: [/^chrome-extension:\/\//, /^moz-extension:\/\//, /^safari-(web-)?extension:\/\//]` and the deployment-skew message ("Failed to find Server Action"). Wait for real noise before adding "Failed to fetch"/"Load failed", because those can hide real outages.
- `app/error.tsx` exports `GlobalError` with context "GlobalError", while `app/global-error.tsx` uses "GlobalLayoutError". The names are confusing; consider "RootError"/"RootLayoutError".
- `STUDENT_NUMBER_PATTERN` misses full-width digits and digits glued to ASCII letters or `_` (`s1234567`, `1234567_`). Input validation (`^\d{7}$`) makes this unlikely in error text; leave it as is, but document it.
- `toCapturedError` passes `Error` instances (AuthError, ZodError) unchanged. That is fine: Sentry serialises only name, message and stack (no `extraErrorDataIntegration` by default). Zod 4.6.7 issues do not include input values by default.
- `debug_meta` is copied without masking. It holds only file names and debug ids, so this is fine.

## Per-question answers

1. **PII:** `beforeSend` rebuilds events from an allowlist on all three runtimes (same `sentryOptions` in `instrumentation.ts` and `instrumentation-client.ts`). `user`, `extra`, `request.data/headers/cookies/query_string`, `server_name`, `modules`, `contexts` other than runtime/os/browser, frame vars and context lines, and breadcrumb `data` are all dropped (verified in code and tests).
   - Remaining channels: (i) breadcrumb `message`, see M1; (ii) exception values built from DB/Auth errors. Postgres messages here are schema-level (constraint names, `RAISE` messages interpolate only years, function names and counts; checked `supabase/migrations`), except `22P02` echoing an input value, and inputs are Zod-validated first. Low risk.
   - Transaction names are route patterns. There are no dynamic segments in `app/`, so URL paths cannot carry IDs. Tags are static `error_context` strings. No attachments, feedback or `setUser`.
   - Paths that bypass `beforeSend`: sessions (S4), client reports (counts only), check-ins (not configured), transactions (none sampled).
   - `beforeSend` exceptions fail closed: the core drops the event when the pipeline throws.
   - E-mail plus 7-digit masking is sufficient for exception values in this app. It is **not** sufficient for breadcrumbs, because names and free text cannot be masked; hence M1.
2. **Conversion:** I spot-checked 24 sites across all categories: budget (5), ledger transfers (3), members (8), app/actions (6), grant/purchase (5), receipt-storage (6), rate-limit, roles/access, system-config, api/receipts, audit-logs, home, and the subsidies manage page.
   - No changed return values, no new throws or swallows, and no user-facing message changes. Mixed sites now split expected from unexpected correctly (`mapTransferRpcError` refactor is equivalent; PGRST116 is excluded on the three `.single()` fetches).
   - Exceptions: `retireMember` (S5).
   - Log lines are preserved, with a slightly changed format. The members and rate-limit log strings asserted by tests are untouched. Count matches: 117 base `console.error` sites → 117 report/capture calls (116 sites + new global-error) plus 1 kept.
   - Missed real failures: silent catches (S6).
3. **Admin check:** the page checks auth → tier 7 redirect → `isAdmin` (excludes tier 7). The action independently runs `resolveAuthWithRoles` + `verifyAdmin` and returns the refusal message without throwing. Tests cover admin, non-admin, tier 7 with the admin flag, unauthenticated, and role lookup failure. Server Actions have Next's Origin check (CSRF), and the messages are fixed. A member cannot burn quota through this action; they can through the public DSN (S2).
4. **Duplicates/quota:** see S1 (should) and S2 (should). Server-side duplicates between the server-component wrapper and `onRequestError` are already deduped by `__sentry_captured__`.
5. **Config:**
   - `sentryOrigin` = `URL.origin` of an https DSN, so it carries no userinfo or path (tests). The browser posts to `https://oN.ingest.us.sentry.io/api/<id>/envelope/`, whose origin matches.
   - Without a token: `sentryEnablesSourceMaps()` is false (`config/sourceMapOptions.js:10-14`), so `devtool` is untouched (`config/webpack.js:186-190`). No source maps are generated or exposed, and nothing is uploaded or created as a release. `telemetry: false`. The implementer's netlogs for both DSN and no-DSN builds show no Sentry hosts.
   - Init is gated on the DSN in both instrumentation files. `onRequestError` and `onRouterTransitionStart` are no-ops without a client.
   - `tracesSampleRate: 0` side effects: S3. Default `tracePropagationTargets` is same-origin only in the browser, so there is no CORS risk to Supabase.
   - When a token is added later, uploads also need `SENTRY_ORG`/`SENTRY_PROJECT`. The docs mention this.
6. **Error UI:** `global-error.tsx` renders its own `<html lang="ja"><body>` with inline styles, the `"use client"` directive, and `error` + `reset` props, which is valid for Next 16.5. Segment boundaries only swap the log call, so I see no hydration or UI regression. Only duplicates (S1).
7. **Dependencies:** the lockfile adds exactly 82 packages, changes 0 versions, removes 0, and adds no `hasInstallScript`. Most are platform-optional native bindings (rollup/rolldown/oxc).
   - Unscoped `sentry@0.50.0` comes from `@sentry/bundler-plugins` and is the official Sentry CLI (`getsentry/toolkit`, FSL-1.1-Apache-2.0, build-time only).
   - `@opentelemetry/api` and the `@sentry/*` packages are expected.
   - Client bundle: rough estimate of +40-55 KB gzip first-load JS with browser tracing, about 15 KB less with `excludeTracing` (S3). Not measured; see the verification list.
8. **Tests:**
   - Good coverage of the allowlist: request, user, extra, contexts, frames, logentry params, non-mutation, malformed URL, DSN gating, CSP variants, admin action matrix, and addMember capture and no-capture.
   - Gaps:
     - The breadcrumb tests *assert* that the message is kept, which encodes M1.
     - No test for a `ui.click` or `console` breadcrumb.
     - No test that an `Error` with own `details` is reduced to its message (SDK behaviour, so this is acceptable).
     - No test for the boundary digest skip (after S1).
     - No test that `beforeSend` exceptions drop the event.
9. **Docs:** natural Japanese overall. The state claims are honest: nothing is sent until the DSN is set and a redeploy happens, and rollback requires a redeploy. Corrections are listed in S7.

## Verification only provable locally / in prod

1. Local, with a DSN in `.env.local` and a dev or prod build, not on port 3000:
   - Both monitoring buttons produce events.
   - In Sentry's raw JSON for each event, check: no `contexts.trace`, no request headers or cookies, and breadcrumbs without messages (after M1).
   - No CSP violation in the console.
   - DevTools: no `sentry-trace`/`baggage` on `*.supabase.co` requests; no session envelopes (after S4).
2. Server Action events from `reportError` and `captureError` arrive on Vercel. This relies on the Node SDK's Vercel keep-alive flush (`node/build/cjs/index.js:3180-3207`), so prove it once in prod with a real failing action, not only with the throwing check.
3. Server breadcrumbs are isolated per request (no breadcrumbs from another user's request in an event). After M1 this matters much less.
4. Client bundle delta: `next build --webpack` First Load JS with and without the PR.
5. Sentry plan features: Client Key rate limit and spike protection availability on the Developer plan; whether the quota period is calendar month or billing cycle.
6. In prod after S8: `environment=production`, `release` = commit SHA, and the alert e-mail arrives for both checks.
