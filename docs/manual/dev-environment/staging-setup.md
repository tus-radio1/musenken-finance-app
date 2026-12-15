# Staging の初期設定

## Supabase プロジェクト

1. production と同じ Supabase Organization に staging プロジェクトを作成します。
2. Region は **Southeast Asia (Singapore)** を選択します。
3. マイグレーションは、`develop` への merge 時にデプロイワークフローが適用します。
4. `receipts` バケットはマイグレーション `20261008120000_ensure_receipts_bucket.sql` で作成されるため、Dashboard での手動作成は不要です。

## staging の初期データ（初回のみ・必須）

デプロイワークフローの `supabase db push` は `seed.sql` を適用しません。seed には、アプリが `transactions.created_by` / `approved_by` に書き込む会計システムユーザー（`9701edd2-bd9d-4d57-9dd6-7235686103bf`、ログイン不可）が含まれます。これが無いと staging で取引の登録が外部キー違反で失敗するため、マイグレーション適用後に一度だけ seed を流します。

```bash
npx supabase link --project-ref gygyuqivcvwgvyuekqvy      # staging
cat supabase/.temp/project-ref                             # gygyuqivcvwgvyuekqvy であることを必ず確認
npx supabase db push --include-seed --remote
npx supabase link --project-ref csphhemmhzayyhlasirc      # production の link に戻す
```

CLI v3 では `--remote` を付けないとローカルのスタックに適用されます。確認プロンプトの既定は No なので、適用するときは `y` を入力します。

**production（`csphhemmhzayyhlasirc`）に link した状態では絶対に実行しません。** seed は冪等なので、staging で再実行しても重複は作られません。

続けて staging の Dashboard（Authentication > Users）で最初の管理者ユーザーを作成し、`local-setup.md` と同じ手順で admin ロールを付与します。

## GitHub Environments

GitHub に `staging` と `production` Environment を作成し、それぞれに次の secrets を設定します。

- `SUPABASE_PROJECT_ID`
- `SUPABASE_DB_PASSWORD`
- `SUPABASE_ACCESS_TOKEN`（Supabase Dashboard の Account Tokens で作成する personal access token）

production には required reviewers を設定し、deployment branch restriction を `main` のみにします。staging の deployment branch restriction は `develop` のみにします。

`develop` と `main` は branch protection を有効にし、必須 status check として `app` と `db` を指定します。

## Vercel と Auth

Vercel では次を設定します。

| Vercel 環境 | 接続先 |
| --- | --- |
| Production | production Supabase |
| Preview | staging Supabase |

各環境へ `NEXT_PUBLIC_SUPABASE_URL`、`NEXT_PUBLIC_SUPABASE_ANON_KEY`、`SUPABASE_SERVICE_ROLE_KEY` を設定します。値は GitHub の secrets と共有・コミットせず、Vercel 側で個別に管理します。

- 同じ変数名で Production 用と Preview 用を別々に作成します（All Environments にしません）。
- Development にはチェックを入れません。`vercel env pull` で `.env.local` が本番の値に上書きされるのを防ぐためです。
- `SUPABASE_SERVICE_ROLE_KEY` は RLS を無視できるため、必ず Sensitive にします。
- `ACCOUNTING_SYSTEM_USER_ID` は Preview に設定しません（staging の会計ユーザーは seed の `9701edd2-…` を使います）。
- 環境変数の変更は既存のデプロイに反映されないため、変更後に Redeploy します。

staging Supabase の Auth 設定で Vercel preview 用の Site URL と Redirect URLs を登録します。チーム名に合わせて `https://*-<team>.vercel.app/**` のようなワイルドカードを使用します。

### 公開サインアップの無効化（production・staging とも必須）

部員アカウントは service role の `auth.admin.createUser` だけで作成するため、公開サインアップは使いません。有効のままだと、公開されている anon key で誰でもアカウントを作り、`authenticated` ロールで RLS を通過できてしまいます。

- Dashboard の Authentication → Sign In / Providers で「Allow new users to sign up」をオフにします。
- Email プロバイダ自体は有効のままにします。オフにするとメールとパスワードでログインできなくなります。
- 確認は公開設定エンドポイントで行えます。`disable_signup` が `true` なら無効です。

  ```bash
  curl -s "$NEXT_PUBLIC_SUPABASE_URL/auth/v1/settings" \
    -H "apikey: $NEXT_PUBLIC_SUPABASE_ANON_KEY" | jq .disable_signup
  ```

- `supabase/config.toml` の `[auth] enable_signup = false` はローカル環境用の設定です。デプロイワークフローは `config push` をしないため、リモートの設定は Dashboard で管理します。`[auth.email] enabled` は Email プロバイダの有効・無効を表すので `true` のままにします（CLI 3.x で非推奨になった `[auth.email] enable_signup` を #276 で置き換えました）。

## 年度更新 cron の確認

年度更新 cron は DB マイグレーションから `private.run_fiscal_year_rollover()` を直接実行します。この関数は `private.rollover_fiscal_year()` を呼んだあと、Vault に ping URL があれば Healthchecks.io へ結果を送ります（[運用手順](../operations/monitoring.md)）。staging と production の各リリースで次を確認してください。

```sql
SHOW cron.timezone;

SELECT jobid, jobname, schedule, command, username, active
FROM cron.job
WHERE jobname = 'update-fiscal-year';

SELECT year, start_date, end_date, is_current
FROM public.fiscal_years
ORDER BY year;

SELECT count(*) AS current_count
FROM public.fiscal_years
WHERE is_current IS TRUE;

SELECT year, start_date, end_date, is_current
FROM public.fiscal_years
WHERE start_date <= (statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date
  AND end_date >= (statement_timestamp() AT TIME ZONE 'Asia/Tokyo')::date;

SELECT *
FROM cron.job_run_details
WHERE jobid IN (
  SELECT jobid FROM cron.job WHERE jobname = 'update-fiscal-year'
)
ORDER BY start_time DESC
LIMIT 20;
```

タイムゾーンは `GMT` または `UTC`、有効なジョブは1件だけで、スケジュールは `0 15 * * *`（毎日 00:00 JST）、コマンドは `SELECT private.run_fiscal_year_rollover();`、所有者は `postgres` である必要があります。現年度は最大1件です。マイグレーション前には `is_current IS TRUE` の重複がないことを確認し、重複があればフラグを明示的に調整してから適用します。期間の重複も上の期間照会で確認してください。

該当する期間がない場合、cron は正常終了する通知付きの no-op です。年度が未作成なら予算画面から作成すると、その場で現年度へ切り替わります。年度が存在するのに現年度が古い場合は、期間の重複や cron 履歴のエラーを調査して原因を解消後、postgres の管理セッション（JWT claim なし）で `SELECT private.rollover_fiscal_year();` を実行するか、次回の定時実行を待ちます。旧 `update-fiscal-year` Edge Function が削除済みで、ジョブが Edge Function を呼ばず SQL を直接呼び出すことも確認します（Vault は ping URL を読むためだけに使い、URL が無い staging では何も送りません）。Vault の `project_url` と `service_role_key` は他の利用者がないことを確認してから削除できます。

## Free plan の注意

Free plan では active project は最大 2 件です。staging はおよそ 7 日間アクセスがないと自動停止するため、Dashboard から再開します。production の個人情報を staging へコピーしません。
