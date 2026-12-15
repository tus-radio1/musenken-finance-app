# テストと CI/CD の現状（初回調査 2026-10-22 / 2026-12-15 更新、`develop` ブランチ）

## 2026-12-15 時点の現状

結論: 2026-10-22 の調査で「無い」としていた E2E テスト、Server Action のテスト、RLS のテスト、カバレッジの下限は、すべて CI で動いています。CI は `app`・`db`・`e2e` の 3 ジョブで、3 つとも `develop`・`main` の必須チェックです。この節より下は 2026-10-22 時点の調査記録で、その後に対応した項目には「対応済み」を付けています。

| 種類 | 2026-12-15 時点 | 実行するジョブ |
| --- | --- | --- |
| Vitest | 135 ファイル・2404 件（`tests/lib/` 76、`tests/actions/` 26、`tests/components/` 22、`tests/pages/` 7、`tests/api/` 1、`tests/` 直下 3）。Vitest 5.1.2。コンポーネントテストは jsdom と `@testing-library/react` を使う | `app` |
| カバレッジ | `npm run test:coverage`。対象は `lib/**`、`app/**/*actions.ts`、`app/api/**/route.ts`。下限は `vitest.config.mts` で全体・`lib/**`・`*actions.ts` ごとに設定。2026-12-15 の実測は全体で statements 92.58%、branches 86.88%、functions 95.49%、lines 94.55% | `app` |
| pgTAP | `supabase/tests/database/` に 56 ファイル。RLS、権限、監査ログ、支援金・資金移動・財布の RPC、領収書の添付ガードなど | `db` |
| E2E（Playwright 1.65.2） | `e2e/` に 24 spec・211 件（`desktop`・`tablet`・`mobile` の 3 project の合計。`npx playwright test --list`）。2026-12-04 から必須チェック | `e2e` |
| 型ドリフト検査 | 必須（`continue-on-error` は外した） | `db` |
| その他 | Node は `.nvmrc`（22）で固定。`.github/dependabot.yml` と、Dependabot の PR を自動でマージする `dependabot-auto-merge.yml` がある。`data-testid` は 9 か所 | — |

まだ無いもの:

- フォーマッタ（Prettier など）の設定と、CI でのフォーマット検査。
- ローカル Supabase につなぐ Server Action の結合テスト。Server Action のテストはモックを使う単体テストで、実 DB を通す確認は E2E が担っています。
- staging へのデプロイ後に Vercel Preview を確認するスモークテスト。

GitHub の設定（[#73](https://github.com/tus-radio1/musenken-finance-app/issues/73) で対応）: Ruleset `protect-develop-main` の必須チェックは `app`・`db`・`e2e`。Environment のデプロイ元は `Production` が `main`、`staging` が `develop` に制限されています。PR の承認は 1 人で開発しているため必須にしておらず（承認 0 件）、代わりに Ruleset から管理者のバイパスを外しました。

---

## 2026-10-22 時点の調査記録

結論（当時）: ユニットテスト（Vitest、161 件）・lint・型検査・ビルド・ローカル Supabase のマイグレーション検証は CI で動いていて、すべて成功しています。一方、E2E テスト、Server Action のテスト、RLS（Row Level Security）のテストは一つもありません。テストが届いているのは `lib/` の純粋関数だけで、`app/**` のカバレッジは 0% です。CI の `db` ジョブでローカル Supabase を起動する仕組みはすでにあるので、これを土台にすれば Playwright による E2E を CI に追加できます。

---

## 現状のテスト構成

### フレームワークと設定

| 項目 | 現状 | 根拠 |
| --- | --- | --- |
| テストランナー | Vitest `^4.1.8`（実行時は 4.1.8） | `package.json` の `devDependencies`、`npx vitest --version` |
| 実行コマンド | `npm test`（= `vitest run`） | `package.json` の `scripts.test` |
| 対象ファイル | `tests/**/*.test.ts` のみ。環境は既定の `node`（jsdom なし）。`@` を repo ルートへの alias に設定 | `vitest.config.mts` |
| カバレッジ | `@vitest/coverage-v8` は導入済み。ただし script、閾値、CI での計測はどれも無い（**対応済み**：`npm run test:coverage` を `app` ジョブで実行し、下限を設定） | `package.json`、`.github/workflows/ci.yml` |
| Lint | ESLint 9 + `eslint-config-next`（core-web-vitals / typescript） | `eslint.config.mjs`、`npm run lint` |
| 型検査 | `tsc --noEmit`（`strict: true`）。`supabase/functions/**` は対象外 | `tsconfig.json`、`npm run typecheck` |
| フォーマッタ | 無し（Prettier などの設定も、CI でのフォーマット検査も無い） | ルートに設定ファイルが無い |
| E2E | 無し（Playwright・Cypress とも未導入）（**対応済み**：Playwright） | `package.json` |
| コンポーネントテスト | 無し（`@testing-library/*` も jsdom も未導入）（**対応済み**：`tests/components/`） | `package.json` |
| DB テスト | pgTAP で監査ログ、権限、年度切替などを検証 | `supabase/tests/database/`、`npx supabase test db --local` |
| 年度切替 cron のテスト | pgTAP で DB 関数とジョブ定義を検証 | `supabase/tests/database/audit_log_expansion.test.sql` |
| E2E 用セレクタ | `data-testid` は 0 件（2026-12-15 時点は 9 件） | `grep -rn "data-testid" app components \| wc -l` → `0` |

### テストファイルの対象（2026-10-22 時点の 7 ファイル。すべて `tests/lib/` 配下の純粋関数）

| ファイル | 対象 | 主な検証内容 |
| --- | --- | --- |
| `tests/lib/account.test.ts` | `lib/account.ts` | 学籍番号から入学年度・初期パスワード・メールを導出する処理、`createUserSchema` |
| `tests/lib/club-ledger.test.ts` | `lib/ledger.ts`、`lib/auth/permissions.ts` | 部全体出納帳の集計（振替を除外、pending/rejected を除外）、財布別残高の表示選択（停止中の財布と合計残高）と、`canViewClubLedger` などの権限判定関数。財布別残高の計算自体は `supabase/tests/database/wallet_balances.test.sql`（pgTAP）で検証 |
| `tests/lib/date.test.ts` | `lib/date.ts` | JST での日付変換、年度境界（3/31、年またぎ） |
| `tests/lib/format.test.ts` | `lib/format.ts` | `formatCurrency` |
| `tests/lib/ledger.test.ts` | `lib/ledger.ts` | 収入・支出の合計、予算残、補助金明細から行を合成する処理 |
| `tests/lib/transfer-validation.test.ts` | `lib/validations.ts`、`lib/schema.ts` | 振替の zod スキーマ |
| `tests/lib/validations.test.ts` | `lib/validations.ts` | UUID、学籍番号、承認ステータス、パスワード強度、予算、部員追加の各スキーマ |

### テストが無い領域

- 領収書アップロード以外の Server Action（`app/actions.ts`、`app/login/actions.ts`、`app/(authenticated)/*/actions.ts`）は、認可チェック、DB 書き込み、`revalidatePath` を含むテストが不足しています。
- 領収書アップロードは `tests/actions/receipt-upload-actions.test.ts` と `tests/lib/receipt-upload-controller.test.ts` で署名 URL 発行・完了確認・ブラウザ直接転送を検証し、`e2e/receipt-direct-upload.spec.ts` で 10 MiB PDF の添付を検証します。
- 領収書の自動削除（Issue #183）は `tests/lib/receipt-cleanup.test.ts` で、偽のクライアントを使って検証します。dry-run が何も変更せずパスを出力しないこと、削除の順序（claim → Storage 削除 → `deleted_at`）、claim が拒否されたパスは残すこと、Storage 削除の失敗は失敗扱いで記録を残すこと、一覧取得のエラーで失敗すること、短いバッチと上限での停止、`verified_at` が null の場合を確認します。孤立ファイルレポートの分類（提出履歴を参照に数える、削除対象の記録、アップロード記録の状態、存在しない参照先）は `tests/lib/receipt-orphan-report.test.ts` です。実 DB・実 Storage での通し確認は、使い捨てのローカル Supabase で手動実行しました。
- 認証のリダイレクト（`proxy.ts`。未ログインなら `/login` へ、ログイン済みで `/login` に来たら `/` へ）。
- `lib/rate-limit.ts`（当時はインメモリで、ログインは IP ごとに 15 分で 5 回まで。現在は DB に永続化し、`tests/lib/` と pgTAP の `rate_limit.test.sql` で検証）、`lib/auth/context.ts`、`lib/roles/access.ts`、`lib/image.ts`、`lib/teams.ts`、`lib/profiles.ts`。
- マイグレーション内の RLS ポリシー 35 件（`grep -c "CREATE POLICY\|create policy" supabase/migrations/*.sql` の合計）。2026-12-15 時点ではマイグレーション 80 件で、`CREATE POLICY` は延べ 119 件（後で置き換えたものも含む）。RLS は pgTAP で検証しています。

---

## 実行結果

ローカル（WSL、Node `v24.21.0`）で実行しました。CI は Node 22 で動くため、バージョンが一致していない点に注意してください。

| コマンド | 結果 |
| --- | --- |
| `npm test` | **Test Files 7 passed (7) / Tests 161 passed (161)**、Duration 588ms（2026-12-15 は 135 ファイル・2404 件がすべて成功） |
| `npm run lint` | exit 0（警告・エラーの出力なし） |
| `npm run typecheck` | exit 0（出力なし） |
| `npx vitest run --coverage --coverage.include='lib/**' --coverage.exclude='lib/database.types.ts'`（レポートは scratchpad に出力し、リポジトリには残していない） | Statements **40.41%** (175/433)、Branches 34.69% (102/294)、Functions 43.75% (42/96)、Lines 40.58% (166/409) |
| 同じコマンドで `app/**`、`lib/**`、`utils/**` を対象にした場合 | All files: Statements **7.01%**。`app/**` 配下の `actions.ts`、`page.tsx`、`create-user.ts` などはすべて 0% |
| `npm run build` | **ローカルでは未実行**。時間がかかるうえ、CI の直近の実行で成功を確認できたため（下記） |
| `supabase db reset --local` / `supabase db lint` | **ローカルでは未実行**。Docker でローカル Supabase を起動する必要があるため。CI の `db` ジョブで成功を確認 |
| リモート Supabase / 本番への操作 | 指示に従い実行していません |

GitHub Actions の直近の実行は `gh run list --limit 12` と `gh run view 39732477152` で確認しました。

| Run | ワークフロー / 契機 | 結果 |
| --- | --- | --- |
| 39732477152 | CI / `develop` への push（PR #38 のマージ） | success（2m29s）。`app` ジョブの lint / typecheck / test / build、`db` ジョブの Start Supabase / reset / lint / types drift はすべて success |
| 39732477088 | Deploy Supabase / `develop` への push | success（24s）。staging にデプロイ |
| 39731745575、39728494551 | CI / `feature/dev-env-ci` の PR | success |

`Check generated types drift` ステップには `continue-on-error: true` が付いているため、ステップが success でも、実際に差分が無かったとは限りません。`gh run view --log` はログを取得できず（0 行）、差分の有無は**未確認**です。`docs/manual/dev-environment/ci-cd.md` には、差分があることが既知だと書かれています。

---

## CI ワークフローの現状

### `.github/workflows/ci.yml`（PR #38 / commit `834b91d` で追加）

- 実行契機: `develop` / `main` 向けの `pull_request` と、両ブランチへの `push`。同じ ref の古い実行は `concurrency` で取り消します。
- `app` ジョブ（ubuntu、Node 22、npm キャッシュ）: `npm ci` → `npm run lint` → `npm run typecheck` → `npm test` → `npm run build`。ビルドにはダミーの Supabase 環境変数（`http://127.0.0.1:54321` と `dummy-*-key`）を渡しています。
- `db` ジョブ: `supabase/setup-cli@v3`（3.6.0）を使い、`supabase start -x studio,imgproxy,mailpit,realtime,edge-runtime,logflare,vector,supavisor` で起動します。auth、storage、PostgREST、postgres-meta は残します。続けて `supabase db reset --local`（全マイグレーションと `seed.sql`）、`supabase db lint --fail-on error` を実行し、最後に型のドリフトを検査します（`continue-on-error: true`）。
- `app` と `db` は独立したジョブです。アプリを実際の DB につないで動かす検証はありません。

### DB デプロイ（`ci.yml` の `db-changes`・`deploy-gate`・`deploy-db`。Issue #73 で `deploy-db.yml` から移行）

- 以前は `deploy-db.yml` が `ci.yml` の成功を待たずに起動していました。実際に、初回の CI が失敗した develop のコミットで staging へのデプロイが成功した例が 3 件あります（`28aff04`、`1c2469d`、`47230df`。いずれも CI の失敗はインフラ起因で、再実行で通った）。
- 現在は `develop` / `main` への push の CI で、`app`・`db`・`e2e` がすべて成功し、`db-changes` が「前回成功したデプロイからマイグレーションに差分あり」と判定した場合だけ、`deploy-gate`（先頭のコミットか、先頭までの差にマイグレーションの変更が無いかを確認）→ `deploy-db`（`supabase link` → `db push --dry-run --remote` → `db push --yes --remote`）の順に進みます。`develop` は `staging`、`main` は `production` の Environment です。
- `workflow_dispatch` は廃止しました。再試行は CI の実行で `deploy-db` ジョブを再実行します（30 日以内）。本番の承認依頼も、この CI の実行の `deploy-db` ジョブに出ます。
- `supabase/config.toml` は対象から外しました（`db push` はマイグレーションだけを適用するため）。
- PR の `db` ジョブは `scripts/ci/check-migrations.sh` で、マイグレーションの順序と既存ファイルの不変性も検査します。
- デプロイ後のスモークテスト（staging に対する疎通確認など）はありません。
- 詳細は `docs/manual/dev-environment/ci-cd.md` を参照してください。

### ブランチ保護と Environment（`gh api` で確認）

| 項目 | 現状 | ドキュメントの想定（`docs/manual/dev-environment/staging-setup.md`） |
| --- | --- | --- |
| Ruleset `protect-develop-main`（active、対象は `develop` と `main`） | ブランチ削除の禁止、non-fast-forward の禁止、必須 status check `app` と `db`（`strict_required_status_checks_policy: false`） | 一致 |
| PR レビュー必須 | **無し**（Ruleset に `pull_request` ルールが無い。`main` の classic protection も `required_approving_review_count: 0`、checks は `null`） | 記載なし |
| `develop` の classic branch protection | 無し（404。Ruleset で代替） | — |
| Environment `Production` | `required_reviewers` あり。`deployment_branch_policy: null` | 「`main` のみ」に制限するとあるが、**未設定** |
| Environment `staging` | 保護ルールなし。`deployment_branch_policy: null` | 「`develop` のみ」に制限するとあるが、**未設定** |
| `Preview`、`Preview – musenken-finance-app`、`Production – musenken-finance-app` | Vercel の Git 連携が作成した Environment（ルールなし） | — |

Environment にブランチ制限が無いため、任意のブランチ上のワークフローから staging のシークレットを使えます（`workflow_dispatch` は廃止したが、制限自体は未設定）。production は required reviewers の承認が必要なので、承認者が止めることはできます。ブランチ制限の設定は GitHub 側の作業で、Issue #73 の残りの手順です。

### Vercel

- リポジトリに `vercel.json` はありません。Vercel の Git 連携だけでデプロイしています（`README.md` の CI/CD 節）。
- Preview は staging Supabase、Production は production Supabase に接続します（`staging-setup.md`）。PR ごとの Preview URL はありますが、そこに対して自動テストを流す仕組みはありません。

### ローカル Supabase

- `supabase/config.toml`: Postgres 17、`[auth.email] enable_confirmations = false`、`site_url = "http://127.0.0.1:3000"`、seed は `./seed.sql`。
- `supabase/seed.sql`: 年度 2026、`Local Demo Team`、`Local Admin`（admin）と `会計`（accounting）のロール、ログインできない会計システムユーザー（`9701edd2-…`）を投入します。**ログインできるユーザーは seed に含まれていません**（最初の管理者は Studio で手動作成）。
- マイグレーションは 27 件で、最新は `20261008120000_ensure_receipts_bucket.sql`（`receipts` バケットを作成）。2026-12-15 時点では 80 件で、最新は `20261224100000_issue183_receipt_attachment_guard.sql`。
- CI の `db` ジョブで起動と reset が成功しているので、同じ構成で E2E 用の DB と Auth と Storage を CI 上に用意できます。

---

## 不足しているもの

優先度の高い順に並べます。2026-12-15 時点の対応状況を各項目の末尾に付けています。

1. **E2E テストが無い。** ログイン、経費申請（領収書アップロード）、承認、出納帳への反映といった主要フローは、どれも自動で検証されていません。→ **対応済み**（E2E 24 spec）。
2. **Server Action と認可のテストが無い。** `app/**` のカバレッジは 0% です。権限判定関数（`lib/auth/permissions.ts`）の単体テストはありますが、Server Action がそれを正しく呼んでいるかは検証されていません。→ **対応済み**（`tests/actions/` 26 ファイル。`*actions.ts` にもカバレッジの下限を設定）。
3. **RLS ポリシー（35 件）のテストが無い。** 会計データを扱うアプリなので、他人の申請が見えない、一般部員が承認できない、といった保証は DB 層で確認するべきです。→ **対応済み**（pgTAP 56 ファイル）。
4. **E2E に使えるテストユーザーとデータが無い。** seed にはログインできるユーザーがいません。ログインは学籍番号から `${studentNumber}@ed.tus.ac.jp` を導出する方式（`lib/account.ts` の `deriveEmail`）なので、その形式のメールで Auth ユーザーを作る必要があります。→ **対応済み**（E2E の global setup が作成）。
5. **ログインのレート制限が E2E の妨げになる。** `app/login/actions.ts` は IP ごとに 15 分で 5 回までに制限しています（インメモリ）。CI では IP がすべて `unknown` などの同じ値になるため、テストごとに UI からログインすると 6 回目以降が失敗します。→ **対応済み**（保存済みセッションの再利用と、ブラウザごとに異なる `x-forwarded-for`）。
6. **カバレッジを CI で計測していない。** 閾値も無いので、テストが減っても検知できません。→ **対応済み**。
7. **型ドリフト検査が `continue-on-error`。** `lib/database.types.ts` がマイグレーションとずれていても CI は通ります。→ **対応済み**（必須の検査に変更）。
8. **ガバナンスの穴。** PR レビュー必須になっていない（`main` も同様）、Environment のブランチ制限が未設定。（`deploy-db.yml` が CI 成功を待たない問題は、Issue #73 で `ci.yml` に統合して解消した。）→ **対応済み**（Environment のブランチ制限は #73 で設定。PR の承認は 1 人開発のため必須にしない）。
9. **年度切替の境界式は DB の pgTAP で確認する。** 型検査対象の Edge Function はありません。
10. **補助的な不足。** フォーマッタの検査が無い。Node バージョンを固定していない（`.nvmrc` も `engines` も無く、ローカル v24 と CI v22 が食い違う）。`dependabot.yml` や `npm audit` が無い。`data-testid` が無い。→ フォーマッタの検査以外は対応済み（`.nvmrc`、`dependabot.yml`、`data-testid` 9 か所）。

---

## 推奨する CI・E2E 整備計画（段階別、優先度付き）

### 段階 0（P0、半日程度）: 既存 CI の小さな補強

- `package.json` に `test:coverage`（`vitest run --coverage`）を追加し、CI の `app` ジョブで実行します。最初は閾値を現状値（`lib/**` で lines 40% 前後）にして、下がらないことだけを保証します。
- `.nvmrc`（`22`）を追加し、`actions/setup-node` の `node-version-file` で参照します。
- GitHub の設定: Environment `staging` を `develop` のみ、`production` を `main` のみにブランチ制限します（ドキュメントの想定どおり）。`main` の Ruleset には PR 必須（承認 1 件以上）を追加します。
- `lib/database.types.ts` を `npm run db:types` で再生成して型検査が通ることを確認し、ドリフト検査の `continue-on-error` を外します（`ci-cd.md` に書かれている手順）。

### 段階 1（P0、2〜4 日）: Playwright E2E をローカル Supabase 上で動かす

**ツール**: Playwright（`@playwright/test`）、Chromium のみ。Next.js 16 の App Router と Server Actions を、実ブラウザと実 Supabase の組み合わせで検証できます。モバイル用の UI（`components/mobile-bottom-nav.tsx` など）もあるので、後からモバイルビューポートの project を追加できます。

**CI での DB と Auth の用意**（新しいジョブ `e2e`）:

1. `supabase/setup-cli@v3`（3.6.0）で `supabase start` を実行します。除外するサービスは `db` ジョブと同じでよく、auth、storage、PostgREST、kong は残します。続けて `supabase db reset --local` を実行します。
2. `supabase status -o env` からローカルの URL、anon key、service-role key を取り出し、`$GITHUB_ENV` に書き込みます。ローカル用の値なので secrets は要りません。
3. **`NEXT_PUBLIC_*` はビルド時に埋め込まれる**ため、`app` ジョブのダミー値を流用せず、実際のローカルキーで `npm run build` してから `npm run start` します（Playwright の `webServer` から起動）。
4. テストユーザーは Playwright の global setup で作ります。service-role クライアントの `auth.admin.createUser({ email: "<7桁>@ed.tus.ac.jp", password, email_confirm: true })` を呼び、`profiles` と `user_roles` に行を追加します。`seed.sql` は staging にも流すので、ログインできるユーザーを `seed.sql` に入れてはいけません。
   - 最低限必要なロール: 一般部員 A（申請者）、一般部員 B（他人のデータが見えないことの確認用）、会計（`会計` ロール）、管理者（admin ロール）。
   - `components/approval-actions.tsx` は自分の申請を承認できない仕様（`isMyTransaction`）なので、申請者と承認者は必ず別のユーザーにします。
5. **レート制限への対策**: setup project で各ロールが UI から 1 回ずつログインし、`storageState` を保存して以降のテストで使い回します。ログイン失敗を確認するテストは 1 つの spec にまとめ、5 回の上限を超えないようにします。

**最初に書くシナリオ**（実在するルートと Server Action から選定）:

| 優先度 | シナリオ | 対象 |
| --- | --- | --- |
| P0 | 未ログインで `/` にアクセスすると `/login` へリダイレクトされる。正しい学籍番号とパスワードならホームへ、誤りならエラーメッセージ | `proxy.ts`、`app/login/page.tsx`、`app/login/actions.ts` |
| P0 | 一般部員が `/applications` で領収書付き経費を登録し、添付と一覧への反映を確認する。10 MiB の PDF は [直接アップロード E2E](../../../e2e/receipt-direct-upload.spec.ts) で検証する | `components/transaction-form.tsx`、`app/receipt-upload-actions.ts`、`createTransaction`（`app/actions.ts`） |
| P0 | 会計または管理者が申請を承認・却下すると（却下は理由つき）、ステータスが変わる。承認した取引は `/ledger` に反映される | `components/approval-actions.tsx`、`updateTransactionStatus` |
| P0 | 権限の境界: 一般部員には承認ボタンが表示されない。一般部員は部員管理（`/members/manage`）や部全体出納帳の作成・財布管理（`canCreateClubTransaction` / `canManageFinancialAccounts` が false の操作）ができない。部員 B から部員 A の申請がどこまで見えるかは、期待する仕様を先に確定してから検証する（この監査では未確認） | `lib/auth/permissions.ts`、RLS |
| P1 | 補助金の申請（`/subsidies`、`createSubsidyItem`）と管理側でのステータス更新（`/subsidies/manage`、`updateSubsidyStatus`） | `app/(authenticated)/subsidies/**` |
| P1 | 財布間の振替（`/ledger`、`createTransfer`）と予算の登録（`/budget`、`upsertBudget`） | `app/(authenticated)/ledger/actions.ts`、`app/(authenticated)/budget/actions.ts` |
| P2 | 部員の追加・退部（`/members/manage`、`addMember` / `retireMember`）、パスワード変更（`/settings`） | `app/(authenticated)/members/manage/actions.ts`、`app/(authenticated)/settings/actions.ts` |

`/admin/users` は当時常に `notFound()` を返していたので（`app/(authenticated)/admin/users/page.tsx`）、対象から外します。このページのファイルは #82 で削除し、今は存在しないルートとして 404 になります。

**セレクタ**: `data-testid` は 0 件なので、まずは `getByRole` と `getByLabel` で書きます。安定しない箇所にだけ `data-testid` を追加します。

**CI の設定**: 実行契機は `ci.yml` と同じにします。CI では `retries: 1`、`trace: "on-first-retry"` とし、失敗時は `playwright-report/` と `test-results/` を artifact として保存します（どちらも `.gitignore` に追加）。安定したら Ruleset の必須チェックに `e2e` を加えます。最初の 1〜2 週間は必須にせず、flaky なテストが無いか様子を見ます。

### 段階 2（P1、2〜3 日）: DB 層と Server Action の統合テスト

- **RLS テスト**: `supabase/tests/*.sql` に pgTAP のテストを置き、`db` ジョブに `supabase test db` を追加します。`transactions`、`subsidy_items`、`profiles`、`user_roles`、`storage.objects`（`receipts`）について、ロールごとに SELECT / INSERT / UPDATE ができるかどうかを確認します。E2E より速く、穴を網羅的に確認できます。
- **Server Action の統合テスト**: Vitest の別設定（例: `vitest.integration.config.mts`、`tests/integration/**`）でローカル Supabase に接続し、`createTransaction`、`updateTransactionStatus`、`createTransfer` の認可分岐と DB の結果を検証します。`next/headers` と `next/cache` はモックします。`e2e` ジョブと Supabase の起動を共有するか、別ジョブにするかは実行時間を見て決めます。
- `lib/rate-limit.ts` のように外部依存の無いモジュールは、通常のユニットテストに追加します。

### 段階 3（P2、随時）: デプロイ後の検証と保守

- `ci.yml` の `deploy-db` の staging デプロイ後に、読み取りだけのスモークテスト（staging の Vercel Preview に対して `/login` が表示されるか）を追加します。production には書き込みを伴う E2E を流しません。
- ~~`deploy-db.yml` を CI の成功後に動かす。~~ **対応済み**：`ci.yml` の中に `needs: [app, db, e2e, db-changes]` を付けたデプロイジョブ（`deploy-gate` → `deploy-db`）としてまとめ、`deploy-db.yml` は削除した（Issue #73）。
- 年度切替 cron: pgTAP で境界条件、権限、ジョブ定義を検証します。
- `.github/dependabot.yml`（npm と GitHub Actions）を追加し、カバレッジの閾値を少しずつ引き上げます。

### ゲーティングのルール（目標）

| ブランチ | 必須チェック | その他 |
| --- | --- | --- |
| `develop` | `app`、`db`、`e2e`（安定したら） | PR 必須（承認なしでも可） |
| `main` | `app`、`db`、`e2e` | PR 必須で承認 1 件以上、`strict_required_status_checks_policy: true`（ブランチが最新であることを要求）、Environment `production` は `main` のみ |

---

## E2E の実行方法

段階 1 の最初の 12 テストを `e2e/` に追加しました（2026-12-15 時点では 24 spec・211 件）。Chromium と実際のローカル Supabase を使い、ログイン、PDF・PNG 領収書付き申請、会計・管理者の承認、自己承認の禁止、班長・部長・他の部員の操作制限を検証します。各テストは固有の概要を使うため、順序に依存せず再実行できます。却下・補助金など、計画中の残りのシナリオは今後追加します。

Node は `.nvmrc` の 22 を使います。以下の DB リセットはローカルのデータを初期化します。

```bash
npm ci
supabase start -x studio,imgproxy,mailpit,realtime,edge-runtime,logflare,vector,supavisor
supabase db reset --local

# ローカルキーを表示せず取り込む。シェルの xtrace は有効にしない。
eval "$(supabase status -o env)"
export SUPABASE_URL="$API_URL"
export NEXT_PUBLIC_SUPABASE_URL="$API_URL"
export NEXT_PUBLIC_SUPABASE_ANON_KEY="$ANON_KEY"
export SUPABASE_SERVICE_ROLE_KEY="$SERVICE_ROLE_KEY"

npm run e2e:install
npm run build
npm run e2e
# DB をリセットせず、もう一度実行してもよい。
npm run e2e
```

`NEXT_PUBLIC_*` はビルド時に埋め込まれるため、必ず上記の環境変数を設定してからビルドします。Playwright の `webServer` が `npm run start` を起動するので、ポート 3000 は空けておきます。global setup は接続先がローカル HTTP URL かを確認し、リモートへの管理 API 呼び出しを拒否します。

global setup が `9900001`〜`9900006`（メールは `<学籍番号>@ed.tus.ac.jp`）の一般部員 A・B、会計、管理者、部長、班長を作成します。会計は `accounting` 型で、管理者権限は付けません。会計にも E2E 班の一般ロールを付けるのは、現状の非部全体 INSERT ポリシーに班所属が必要なためです。専用の `team` 型班と `general` 型公開グループを使い、`seed.sql` は変更しません。既存のテストユーザーはパスワードとロールを更新し、E2E 用と識別できない既存ユーザーは上書きしません。

パスワードは実行ごとに生成します（必要なら `E2E_PASSWORD` で指定）。各ロールは実フォームで 1 回ログインし、`e2e/.auth/` の保存済みセッションを各 spec が再利用します。6 ロールで IP 単位の上限（5 回）を超えないよう、setup の各ブラウザには異なるローカル IP の `x-forwarded-for` を設定します。ログイン失敗テストは別のコンテキストで 1 回だけ実行し、アプリのレート制限は変更しません。

結果は `playwright-report/`（`npx playwright show-report` で表示）、失敗時のスクリーンショットや CI の初回リトライの trace は `test-results/` に保存します。認証状態と両ディレクトリは Git 管理外です。CI の `e2e` ジョブはローカルキーでビルドし、HTML report は成否にかかわらず、`test-results/`（trace を含む）は失敗時だけ、それぞれ 7 日間保存します。認証情報を含み得るため、artifact の扱いには注意します。`e2e` は 2026-12-04 から必須チェックです。インフラ起因の失敗（`supabase start` のポート 54322 の競合、Playwright ブラウザ導入時の apt 失敗）は、`scripts/ci/supabase-start.sh` によるポート予約と再試行、ブラウザ導入の 1 回再試行で吸収します。再試行で通った flaky テストの件数は、ジョブのサマリーに表示します。詳細は `docs/manual/dev-environment/ci-cd.md` を参照してください。

段階 0 のリポジトリ内の未対応分も追加しました。`npm run test:coverage` は `lib/**`（生成 DB 型を除く）の lines 40% を下限とし、既存の `app` ジョブで実行します。Node は `.nvmrc` を参照します。型ドリフトの必須検査と pgTAP は既存の `db` ジョブを継続します。GitHub Environments のブランチ制限・main の PR 承認設定はリポジトリ外の設定なので、管理側で別途確認します。

### E2E の project と spec の対応（Issue #74）

`playwright.config.ts` には 3 つの project があります。機能テストは `desktop`（1440x1000）だけで動かし、CI の実行時間を増やさないようにしています。

| project | 画面幅 | 動かす spec |
|---------|--------|-------------|
| `desktop` | 1440px | `mobile-expenses.spec.ts` を除くすべて |
| `tablet` | 810px（iPad gen 7 を Chromium で実行） | `responsive.spec.ts` のみ |
| `mobile` | 412px（Pixel 7） | `responsive.spec.ts` と `mobile-expenses.spec.ts` |

Issue #74 で次の 3 つの spec を追加しました。いずれも専用のデータだけを使い、各テストの後に後始末をします。

- `e2e/member-add.spec.ts`（desktop）: 会計が `/members/manage` から部員を追加し、初期パスワードの表示、一覧への反映、仮部員ロールと初回変更フラグ、表示されたパスワードでのログイン（`/settings` に限定されること）を確認します。登録済みの学籍番号が拒否されることも確認します。Server Action、Auth 管理 API、操作者の権限で動く RPC（`initialize_member`）をまとめて通す唯一のテストです。
- `e2e/budget.spec.ts`（desktop）: 会計が `/budget` で現在年度の予算額と繰入金を更新し、再読み込み後の表示と DB の値を確認します。負の金額が弾かれることも確認します。他の spec が読む `E2E Team` と `E2E Open` の予算には触れず、専用の会計グループと予算を作ります。グループは後始末で無効にします。
- `e2e/mobile-expenses.spec.ts`（mobile のみ）: スマートフォン幅で領収書（PNG・PDF）付きの経費を申請し、カード表示から署名付き領収書を開けることを確認します。

新しい E2E を追加するときの約束事です。

- 学籍番号は用途ごとの予約範囲から取ります。`password-change` は 9600000〜9699999、`member-soft-delete` は 9700000〜9799999、`member-add` は 9800000〜9899999、固定のテストユーザーは 9900001 以降です。
- 申請や取引は固有の文字列を持たせ、`?q=` の検索 URL で探します。一覧の何番目かには頼りません。
- 後始末は `test.afterEach` で行い、失敗したら例外を投げます。取引は `deleted_at` で論理削除し、部員は Auth ユーザーを BAN して論理削除し（削除はしません）、会計グループは `is_active = false` にします。
- 新しいアカウントでのログインは、ランダムな `x-forwarded-for` を付けた新しいコンテキストで行います。ログインの回数制限が IP ごとにかかるためです。
- `test` と `expect` は `@playwright/test` からではなく `e2e/test.ts` から import します。`e2e/test.ts` はどのテストでも CSP 違反（ブラウザのコンソールに出る Content Security Policy のエラー）を記録し、1 件でもあればテストを失敗させます。テスト中に `browser.newContext()` で開いたコンテキストも対象です（Issue #76）。
- 新しい spec は、`--repeat-each=5 --retries=0` で 5 回続けて通ることを確認してから入れます。CI は `retries: 1` なので、flaky が見逃されないようにするためです。

`initialize_member`（部員追加の RPC）は、`仮部員` という名前の全体ロールがちょうど 1 件であることを要求します。このロールは migration が作るので、global setup は同名の E2E 用ロールを作らず、既存のロールを使います。以前の実行で作られた E2E 用の複製（id が `e2e00000-0000-4000-8000-000000000016`）は、global setup が削除します。

---

## 関連ドキュメント

- `docs/manual/dev-environment/ci-cd.md`: ワークフローとマイグレーションの流れ
- `docs/manual/dev-environment/local-setup.md`: ローカル Supabase と最初の管理者の作成
- `docs/manual/dev-environment/staging-setup.md`: staging、GitHub Environments、Vercel の設定
