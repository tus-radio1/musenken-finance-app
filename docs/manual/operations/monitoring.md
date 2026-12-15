# 監視の手順

定期処理（バックアップ、年度切替、領収書の日次清掃）が止まったことは Healthchecks.io で、アプリのエラーは Sentry で検知する。通知はどちらも部の Gmail に届く。バックアップ自体の方針は [backup-restore.md](backup-restore.md) にある。

`（PR で導入予定）` と付いた項目は、まだ存在しない。導入状況は [README.md](README.md) を参照する。

## 1. Healthchecks.io

Hobbyist プラン（無料、チェック 20 件）を、部の Gmail のアカウントで使う。通知先（Email 連携）は部の Gmail にし、「down のとき」と「復旧したとき」の両方を通知する。

Healthchecks は、期限までに成功の ping が届かないと「down」にして通知する。実行されなかった場合、失敗した場合、プロジェクトが停止していた場合を、区別せずにすべて検知できる。

| チェック名 | 周期（Cron） | タイムゾーン | 猶予（Grace） | ping する側 |
| --- | --- | --- | --- | --- |
| `backup-weekly` | `17 3 * * 1` | `Asia/Tokyo` | 1 日 | GitHub Actions の週次バックアップ（`.github/workflows/backup.yml`）。URL は GitHub の secret `HEALTHCHECKS_BACKUP_PING_URL` |
| `fiscal-year-daily` | `0 0 * * *` | `Asia/Tokyo` | 2 時間 | Supabase 本番の pg_cron による年度切替。URL は本番 Vault の secret `healthchecks_fiscal_year_ping_url` |
| `receipt-cleanup-daily` | `41 3 * * *` | `Asia/Tokyo` | 12 時間 | GitHub Actions の領収書の日次清掃（`.github/workflows/receipt-cleanup.yml`）。URL は GitHub の `receipt-cleanup` Environment の secret `HEALTHCHECKS_RECEIPT_CLEANUP_PING_URL`。未導入の間は作らない |

Cron 形式のチェックに時間帯を指定できるかは、画面で確認する（要確認。S5 の作成時に確認する）。指定できない場合は、UTC の cron に直す（`backup-weekly` は `17 18 * * 0`、`fiscal-year-daily` は `0 15 * * *`、`receipt-cleanup-daily` は `41 18 * * *`）。

### 新しいチェックは、最初の ping が届くまで通知しない

作成直後のチェックは「New」で、ping が一度も届いていないと監視されない。URL を配線したあと、手動で 1 回 ping を送って有効にする（arm する）。

```bash
curl -fsS -m 10 "<ping URL>"
```

有効にしたあと、本物のジョブが ping を送らなかったときに、チェックが down になる。配線を忘れたまま「New」のままにすると、何も通知されない。

通知の経路は、Healthchecks の「Send test notification」を 1 回押して、部の Gmail にメールが届くことで確認する。

### 注意: ping URL は秘密にする

URL を知っていれば、誰でも「成功」を送れる。GitHub の secret と本番の Vault にだけ置き、Git・Issue・チャットに書かない。漏れた可能性があれば、Healthchecks の「Change ping URL」で URL を変え、GitHub の secret か Vault を更新し、手動で ping して有効にし直す。

## 2. `backup-weekly`

### 何が起きると down になるか

- 週次のバックアップが、月曜 03:17（JST）から 1 日以内に成功しなかった
- ワークフローが実行されなかった（無効になっている、GitHub が実行を落とした）
- ワークフローが失敗し、`/fail` が送られた（すぐに down になる）

バックアップのジョブは、開始時に `/start`、成功時に成功、いずれかの手順が失敗したときに `/fail` を ping する。

### 通知が来たときの最初の対応

1. GitHub の Actions タブで、Backup ワークフローの直近の実行を開く。
2. 実行が見つからない、または無効になっている場合は、下の「60 日で定期実行が止まったとき」へ進む。
3. 失敗していた場合は、ログの失敗した手順の名前を見る。ログは公開されているが、個人情報は出さない設計である（出るのは固定のメッセージ、件数、終了コードだけ）。ログに領収書の名前やデータが出ていたら、設計の不具合なので、すぐシステム担当に伝える。
4. 原因が一時的なもの（ネットワークなど）に見えるときは、Run workflow で手動実行する。成功すれば、チェックは up に戻る。
5. 原因が分からない、または繰り返し失敗するときは、システム担当に連絡する。それまで、直近に成功した世代は B2 に残っている。

よくある原因:

| 原因 | 見分け方 | 対応 |
| --- | --- | --- |
| 本番プロジェクトの一時停止 | `fiscal-year-daily` も down になる。ログに DB へ接続できない旨が出る | 下の「本番プロジェクトが停止したとき」 |
| B2 の上限に達した | アップロードの手順で失敗する | 下の「B2 の上限に達したとき」 |
| DB のパスワードを変えた | 接続の手順で失敗する | `BACKUP_DB_URL` を更新する（[backup-restore.md](backup-restore.md) の「鍵の入れ替え」） |
| キーの失効・入れ替え | 認証の手順で失敗する | 該当のキーを更新する |
| `receipts/` の中に復号できない名前がある | 領収書の複製の手順で失敗する。暗号化のパスフレーズを間違えた・入れ替えたとき、または B2 の Web 画面で `receipts/` の下にフォルダを作って `.bzEmpty` の目印ができたときに起きる | パスフレーズを元に戻す。B2 の Web 画面では `receipts/` の下にフォルダを作らない（できてしまった目印は、システム担当が確認して消す） |
| 空の secret・variable | 事前確認の手順が、名前だけを挙げて失敗する | `backup` Environment に設定する |

### 60 日で定期実行が止まったとき

public リポジトリでは、60 日間リポジトリに動きがないと、GitHub が定期実行を自動で無効にする。無効になると何も実行されず、ワークフローからの失敗メールも来ない。気付けるのは、このチェックの down だけである。

1. Actions タブ → Backup → 無効になっていれば、Enable workflow を押す。
2. Run workflow で、`main` に対して手動実行する。
3. 成功したことと、Healthchecks のチェックが up に戻ったことを確認する。

リポジトリに動きがあれば、60 日のカウントは更新される。通常の開発が続いていれば起きにくいが、代替わりや長期の休みの間は起きやすい。

### B2 の上限に達したとき

B2 の保存量・取引の上限は、無料枠に合わせてある（課金されない代わりに、上限を超えるとアップロードが失敗する）。上限に達すると、バックアップが失敗し、`/fail` で通知される。保存量が 10 GB の 75 % に達した時点で、B2 から部の Gmail にメールが届く。

1. B2 の画面で、バケットの保存量を確認する。非表示にされた古い世代と、未完了のアップロードも保存量に数えられる。
2. 領収書は削除せず追加のみなので、B2 の使用量は年々増え、年数がたつと本番のバケットより大きくなる。
3. 上限に近い場合は、古い年度の領収書を Box などの別の無料の保管先へ移す（暗号化したまま）ことを、会計担当とシステム担当で決める。決めずに上限を上げない（上限を上げると課金が発生する）。
4. 対応したあと、手動実行して成功を確認する。

## 3. `fiscal-year-daily`

### 何を見張っているか

年度切替の cron（`update-fiscal-year`）は、**毎日** 00:00（JST）に動く（cron は UTC の `0 15 * * *`）。年 1 回ではない。そのため、関数が「年度を切り替えなかった」ことは、普通の日には正常である。

チェックが判定するのは、実行後の状態である。成功の ping は、**今日の日付（JST）を含む年度がちょうど 1 つあり、それが現行年度（`is_current`）になっている**ときに送られる。

| 状況 | 送られるもの | 結果 |
| --- | --- | --- |
| 今日を含む年度がちょうど 1 つで、現行年度になっている | 成功の ping | up のまま |
| 今日を含む年度が無い（次の年度が未登録など） | `/fail` | すぐ down |
| 年度切替の関数が例外で終わった | 何も送られない（実行がロールバックされるため） | 猶予（2 時間）のあとに down |
| 本番プロジェクトが停止している、または Vault に URL が無い | 何も送られない | 猶予のあとに down |

毎日の ping なので、本番プロジェクトの一時停止も、約 1 日と 2 時間以内に分かる。

`SELECT private.rollover_fiscal_year();` が返す true・false は、判定に使わない。毎日 false が返るのが普通だからである。

### 通知が来たときの最初の対応

1. 下のどれに当たるかを確認する。
   - 今日を含む年度が無い場合（次の年度が未登録など。3 月下旬〜4/1 に起きやすい）は、会計担当とシステム担当で、年度のデータを確認して登録する。次の 00:00（JST）に切り替わり、チェックが up に戻る。
   - 本番プロジェクトが停止している場合は、下の「本番プロジェクトが停止したとき」へ進む。
2. 本番の SQL Editor で、`fiscal_years` に今日を含む年度が 1 つだけあり、現行年度になっているかを確認する（読み取りのみ）。
3. 2 つ以上の行が今日を含む場合は、年度の期間が重なっている。会計担当とシステム担当で修正する。この場合、関数は例外で終わるため、`/fail` ではなく猶予後の down になる。
4. 原因を直したあとは、次の 00:00（JST）に ping が届き、チェックが up に戻ることを確認する。

### 本番プロジェクトが停止したとき

1. Supabase の dashboard で、対象プロジェクトを再開する（[backup-restore.md](backup-restore.md) の「一時停止からの再開」）。
2. アプリの画面が開くことを確認する。
3. 年度切替は日付で判定するので、4/1 をまたいで停止していても、再開後の次の 00:00（JST）に切り替わる。再開後は、その翌朝にチェックが up に戻ることを確認する。
4. `backup-weekly` も down になっていれば、再開後に手動で実行する。

### 本番の Vault に ping URL を登録する（S6）

**本番への書き込みになるため、実行前に承認を得る。** 年度切替の通知のマイグレーション（`20261213100000_fiscal_year_rollover_heartbeat.sql`）が本番に反映されたあとに行う。Vault に URL が無い間も年度切替は動くが、ping は送られない（ローカル・CI・staging では、これが通常の状態である）。URL の値はここに書かない。

本番の SQL Editor で実行する。

```sql
select vault.create_secret(
  '<healthchecks fiscal-year ping URL>',
  'healthchecks_fiscal_year_ping_url',
  'Healthchecks ping URL for the update-fiscal-year cron job'
);
```

URL を変えるとき:

```sql
select vault.update_secret(
  (select id from vault.secrets where name = 'healthchecks_fiscal_year_ping_url'),
  '<new URL>'
);
```

そのあと、チェックを手動の ping で有効にし（上記）、次の 00:00（JST）に ping が届くことを確認する。staging には登録しない。Vault に登録が無い環境（ローカル、CI、staging）では、年度切替は動くが、ping は送られない。

### 不要な Vault の secret を削除する（S7）

**本番への書き込みになるため、実行前に承認を得る。** 2026-04 のマイグレーションの手順で、`project_url` と `service_role_key` を本番の Vault に入れた可能性がある。Edge Function はもう無く、これらは使われていない。`service_role_key` は強い権限を持つので、使わないまま残さない。

1. 読み取りで確認する: `select name, created_at from vault.secrets;`
2. 存在する場合だけ削除する: `delete from vault.secrets where name in ('project_url','service_role_key');`

## 4. Sentry

アプリのエラーを、Sentry の Developer プラン（無料）で受け取る。コードは導入済みで、DSN を設定するまでは何も送らない。アカウントは部の Gmail で作る（1 ユーザーの制限があるため、共有のアカウントになる）。

### 送るもの・送らないもの

- 送る: サーバー側（画面の描画、Route Handler、Server Action）で起きた例外と、ブラウザで起きた例外。例外の種類とメッセージ、スタックトレース（関数名と行番号だけ）、タグ、リリースと環境、場所の手がかり。場所の手がかりは、ブラウザのエラーでは URL のパス（クエリ文字列は除く）、サーバーのエラーではルート名（`transaction`。例: `POST /admin/monitoring`）と、どの処理で起きたかを示すタグ `error_context`。
- 送らない: リクエストの本文、Cookie、ヘッダー、クエリ文字列、ユーザー情報、付随データ（`extra`）、スタックの変数値とソースの抜粋、ホスト名。パンくず（エラーの直前の操作の記録）は、種類（`navigation`、`fetch` など）と時刻だけを送り、本文と付随データは送らない。画面操作（`ui.*`）とコンソール出力のパンくずは丸ごと送らない。
- 使わない: エラー以外の計測。性能の計測（tracing）、画面の録画（Replay）、ログ、セッション（ページを開くたびに送られる利用状況）はすべて止めてある。トレース用のコードもビルドから外している。
- 「送るもの」は許可リスト方式で組み立てる（`lib/sentry-options.ts`）。リストにない項目は、新しく増えても送られない。
- 個人情報の扱い: `sendDefaultPii` を無効にする。そのうえで、送る文字列の中のメールアドレスと 7 桁の学籍番号を伏せ字にする（エラーメッセージに紛れ込むことがあるため）。氏名や備考のような自由な文字列は、パターンで伏せ字にできない。そのため、そうした文字列が入りうるパンくずの本文は送らない。Sentry 側でも、Data Scrubber と、IP アドレスを保存しない設定を有効にする。ユーザーの紐付け（`setUser`）はしない。
- `app/` と `lib/` の `console.error` のうち、想定外の失敗を表すものは Sentry にも送る（`lib/report-error.ts` の `reportError`）。入力の誤り、権限がない、重複登録のような通常の結果は送らない。DB や Auth のエラーは、種類・メッセージ・スタックだけが送られ、行の値が入りうる `details` と `hint` は送られない。素のオブジェクトで返ってきたエラーは、`message` と `code` だけで作り直したエラーを送る。
- error.tsx（画面のエラー表示）に届いたエラーのうち、`digest` が付いたものはサーバーで起きたもので、すでにサーバー側から送られている。二重に送らないよう、ログだけ残す。
- 次のエラーは無視する: ResizeObserver の警告、中断された通信（`AbortError`）。
- DB 障害のように同じ失敗が繰り返されると、1 件ずつ送るので枠を速く使う。通知が来たら、原因を直すか、DSN を外して止める。

### 有効にする範囲

- DSN（送信先の URL）は、Vercel の環境変数 `NEXT_PUBLIC_SENTRY_DSN` として、**Production だけ**に設定する。Preview と staging には設定しない（枠の節約。必要になったら足す）。
- DSN が無いときは、Sentry への送信は起きない（SDK は無効）。アプリとテストの動きは今までと同じ。ビルドには SDK のコードが含まれるが、通信はしない。
- ブラウザから Sentry へ送るため、CSP の `connect-src` に送信先を足す。DSN から自動で組み立て、DSN が無いときは足さない。トンネル用の経路は作らない。広告ブロッカーなどでブラウザ側の一部のエラーが届かないことがあるが、重要な失敗（Server Action、描画、Route Handler）はサーバー側で捕まえる。
- DSN は公開される値（ブラウザに配られる）だが、Git に書かず、Vercel の画面で設定する。
- 値はビルド時に埋め込まれる。設定・削除したあとは、**再デプロイしないと反映されない**。

### 枠

Developer プランの上限は、エラー 5,000 件、保持 30 日、1 ユーザー、通知はメールのみ（2026-12 時点で確認した内容。数え方の期間は要確認）。上限に達すると、その期間の残りは記録されない。同じ原因で大量のエラーが出ると枠を使い切るので、通知が来たら早めに直す。DSN のキーには Sentry 側で受信数の上限を設定する（設定 S8 の手順 3 の後）。DSN はブラウザに配られる公開の値で、誰でもイベントを送れるため、この上限が枠を守る手段になる。

### 設定（S8）

1. 部の Gmail で Sentry のアカウントを作り、プラットフォームを Next.js にしてプロジェクトを作る。
2. Settings → Security & Privacy で、Data Scrubber と既定の scrubber を有効にし、「Prevent storing IP addresses」を有効にする。
3. Alerts で、新しい issue が出たときにメールで通知するルールを作る。あわせて、Settings → Client Keys で、DSN のキーに受信数の上限（Rate Limits）を設定する。
4. Vercel の Environment Variables に、`NEXT_PUBLIC_SENTRY_DSN` を Production だけに設定し、再デプロイする。
5. アプリを通して確認する。管理者でログインし、`/admin/monitoring`（エラー通知の確認）を開く。「ブラウザ側のエラーを発生させる」と「サーバー側のエラーを発生させる」を 1 回ずつ押し、どちらも Sentry に記録され、部の Gmail にメールが届くことを確認する。`sentry-cli send-event` では、メールの通知しか確認できず、CSP と SDK の接続は確認できない。

### スタックトレースを読みやすくする（ソースマップ）

ブラウザ側のスタックトレースは、本番のビルドで圧縮されるため、そのままでは読みにくい。これを読めるようにするために、本番のビルドでだけ、ソースマップを Sentry へ送る。

- 送る条件: ビルドの環境に `SENTRY_AUTH_TOKEN` があること。Vercel の Production にだけ設定する（Sensitive にする）。値は、Sentry の組織トークン（Organization Token、scope は `org:ci`）を使う。値は Git やチャットに書かない。
- 送り先: 組織 `i-5r`、プロジェクト `musenken-finance-app`（US リージョン）。どちらも秘密の値ではないので、`next.config.ts` に直接書いてある。`SENTRY_ORG` と `SENTRY_PROJECT` の環境変数は不要である。
- 送らないとき: トークンが無いビルド（Preview、CI、E2E、ローカル）は、何も送らず、Sentry への通信も起きない。ソースマップも作らない。
- 公開しない: ブラウザ向けのソースマップは、送信のあと、ビルドの出力（`.next/static`）から削除する。そのため、配信されることはない。
- 送信が失敗しても、ビルドは失敗しない（トークンの誤りや、Sentry 側の障害など）。代わりに、Vercel のビルドログに `[sentry] source map upload failed: …` という警告が出る。スタックトレースが読めなくなったら、この警告と、トークンの有効期限・scope を確認する。

### 確認用の画面

`/admin/monitoring` は、管理者だけが使える。管理者以外には「アクセス権限がありません」と表示し（tier 7 のアカウントはトップへ戻す）、Server Action を直接呼ばれても拒否する。エラーのメッセージは固定で、利用者のデータは含まない。送られたエラーは、Sentry で `Sentry monitoring check` を探すと見つかる。サイドバーにはリンクを置いていないので、URL を直接開く。

### 止めるとき

Vercel の `NEXT_PUBLIC_SENTRY_DSN` を削除し、再デプロイする。再デプロイしないと、古い DSN が埋め込まれたまま送り続ける。

### 通知が来たときの最初の対応

1. 通知のメールから issue を開き、メッセージとスタックトレースを見る。ユーザーの情報は付かないので、再現の手がかりは、ルート名または URL のパス、`error_context` タグ、発生時刻になる。
2. 部員が影響を受けているかを、画面で再現して確認する。
3. 個人情報（メールアドレス、学籍番号）が Sentry に載っていた場合は、システム担当に伝える。伏せ字の処理を直す。issue の削除も検討する。
4. 修正は通常の PR で行う。直ったら、Sentry の issue を解決済みにする。

## 5. Vercel Speed Insights

本番の表示速度（Web Vitals: TTFB、FCP、LCP、INP、CLS）を、実際に使っている部員のブラウザで計測する。遅い画面を、推測ではなく計測値で見つけるために使う（Issue #79）。通知は送らない。

### 送るもの・送らないもの

- 送る: Web Vitals の値、URL のパス、ルート名（例: `/ledger`）、端末の種類などの Vercel が集める情報。
- 送らない: クエリ文字列と `#` 以降。一覧の絞り込み条件（部員名の検索語など）が入るため、送る前に取り除く（`lib/speed-insights.ts` の `dropQueryAndHash`）。Cookie やユーザー情報も送らない。
- 送信先は同じオリジン（`/_vercel/speed-insights/…`）なので、CSP の変更は要らない。

### 有効にする範囲

- Vercel の **Production だけ**で計測する（`VERCEL_ENV` が `production` のときだけ、`app/layout.tsx` が計測用のコンポーネントを描画する）。Preview・ローカル・CI・E2E では何も読み込まない。
- コードが入っていても、Vercel の画面で有効にするまでは計測されない（スクリプトが返らない）。

### 枠

プランごとに、計測できるデータ点の数と保持期間に上限がある。有効にするときに、Vercel の画面で上限と料金を確認し、ここに書き足す（要確認）。

### 設定

1. Vercel のプロジェクトを開き、Speed Insights のタブで「Enable」を押す。
2. 次の本番デプロイのあと、本番の画面を開き、ブラウザの開発者ツールの Network で `/_vercel/speed-insights/script.js` が 200 で返ることを確認する。
3. 数時間から数日たつと、Speed Insights のタブに値が出る。

### 計測値の記録

`/` と `/ledger` の p50・p95 を、[performance.md](../project-status/performance.md) に記録する。値はデータ点が十分に集まってから読む（少ないと p95 がぶれる）。

### 止めるとき

Vercel の Speed Insights のタブで無効にする。コードはそのままでよい（スクリプトが返らなくなるだけで、画面の動きは変わらない）。

## 6. `receipt-cleanup-daily`

領収書の日次清掃（Issue #183）を見張る。清掃は、アップロード用の URL を発行してから 24 時間たっても取引・支援金に添付されなかったファイルを、本番の Storage から削除する。対象は、#183 以降に発行され、アップロード記録（`receipt_upload_intents`）のあるファイルだけである。既存の孤立ファイル 58 件と、取引・支援金・提出履歴・削除履歴のどれかが参照しているファイルは、削除されない。

### 仕組み

| 項目 | 内容 |
| --- | --- |
| ワークフロー | `.github/workflows/receipt-cleanup.yml`。毎日 03:41（JST）、GitHub Actions の cron `41 18 * * *`（UTC）。`main` だけで動く。`workflow_dispatch`（Run workflow）で手動実行もできる |
| 実行内容 | `scripts/cleanup-receipt-uploads.mjs`（`npm run cleanup:receipts`）。候補の取得 → 1 件ごとに DB のロック下で参照を再確認 → Storage の API で削除 → 記録に `deleted_at` を付ける。SQL でファイルを消すことはしない |
| Environment | `receipt-cleanup`（`main` ブランチだけに制限する。`staging` と `production` は DB のデプロイ専用なので使わない） |
| secret | `SUPABASE_SERVICE_ROLE_KEY`（本番の service-role キー）、任意で `HEALTHCHECKS_RECEIPT_CLEANUP_PING_URL`。どちらも `receipt-cleanup` Environment に置く。値は Git・Issue・チャットに書かない |
| 変数 | `SUPABASE_URL`（本番プロジェクトの URL。秘密ではない）、`RECEIPT_CLEANUP_APPLY`（`true` のときだけ、定期実行が実際に削除する） |
| ログに出るもの | 件数だけ。ファイルのパスや利用者の ID は出さない設計である。出ていたら設計の不具合なので、すぐシステム担当に伝える |
| 上限 | 1 回の実行で最大 5,000 件（500 件 × 10 回）。超えた分は翌日に回る |

service-role キーは `receipt-cleanup` Environment の、この 1 ジョブだけが使う。バックアップ用の secret とは別に管理する。キーを入れ替えたときは、この secret も更新する。

### 導入の手順（dry-run から始める）

導入は、次の順に進める。途中で数字が想定と違えば、先へ進まずシステム担当に相談する。

1. 前提を確かめる。Issue #183 のマイグレーション（`20261224100000`）が本番に反映されていて、アプリ側（アップロード記録の書き込み）も本番に出ている。アプリ側が出る前は記録が 0 件なので、清掃の対象も 0 件になる。
2. GitHub の Settings → Environments で `receipt-cleanup` を作り、デプロイできるブランチを `main` だけにする。
3. 上の表の secret と変数 `SUPABASE_URL` を設定する。`RECEIPT_CLEANUP_APPLY` は、まだ作らない。
4. Healthchecks にチェック `receipt-cleanup-daily` を作る（周期と猶予は 1 節の表）。ping URL を secret に入れ、1 節の手順で手動に 1 回 ping して有効にする。
5. Actions タブ → Receipt cleanup → Run workflow で、`apply` を **外したまま**（dry-run）手動実行する。ログに `receipt-cleanup mode=dry-run …` の 1 行が出て、成功する。`candidates` は、記録があり 24 時間以上たった未添付の件数で、`verified`（完了確認済み）と `never_verified`（完了確認がない。放置されたアップロード）の内訳が付く。
6. 数日、定期実行（dry-run）を続け、`candidates` の数が想定の範囲にあることを確認する。必要なら、承認を受けたうえで `npm run report:orphans` を本番に対して実行し、`intent_state=` の件数と見比べる（本番への実行は [features.md](../project-status/features.md#読み取り専用の孤立ファイルレポート) のとおり事前承認が必要）。
7. `apply` を **入れて** 1 回だけ手動実行する。ログに `receipt-cleanup mode=apply … deleted=<件数> retained=0 failed=0` が出て、成功する。`retained` は、候補を取得したあとに参照されたため残したファイルの件数で、0 でなくても異常ではない。
8. 問題がなければ、変数 `RECEIPT_CLEANUP_APPLY` を `true` にする。翌日から、定期実行が実際に削除する。

止めるときは、変数 `RECEIPT_CLEANUP_APPLY` を削除する（または `true` 以外にする）。ワークフローを変更する必要はない。定期実行は dry-run に戻る。

### 何が起きると down になるか

- 03:41（JST）から 12 時間以内に、成功の ping が届かなかった
- ワークフローが実行されなかった（無効になっている、GitHub が実行を落とした）
- ジョブが失敗し、`/fail` が送られた（すぐに down になる）

dry-run でも、実行が成功すれば ping は届く。削除が有効になっているかは、Healthchecks では分からない。ログの `mode=` で見る。

### 通知が来たときの最初の対応

1. Actions タブで、Receipt cleanup の直近の実行を開く。
2. 実行が見つからない、または無効になっている場合は、下の「60 日で定期実行が止まったとき」へ進む。
3. 失敗していた場合は、ログの `receipt-cleanup …` の行と、その下のエラー行を見る。エラー行には、エラーコードと、利用者の ID・パスを伏せたメッセージが出る。
4. 原因が一時的なもの（Storage や DB の一時的な障害）に見えるときは、Run workflow で手動実行する（`apply` は、定期実行が削除を有効にしているときだけ入れる）。失敗したファイルは記録を残してあり、翌日の実行でも再試行される。

よくある原因:

| 原因 | 見分け方 | 対応 |
| --- | --- | --- |
| service-role キーの入れ替え・失効 | `list_receipt_cleanup_candidates failed` に `401` や認証のエラー | `receipt-cleanup` Environment の secret `SUPABASE_SERVICE_ROLE_KEY` を更新する |
| 本番プロジェクトの一時停止 | `fiscal-year-daily` や `backup-weekly` も down になる。接続できない旨のエラー（`fetch failed` など） | 本番プロジェクトを再開する（[backup-restore.md](backup-restore.md) の「一時停止からの再開」） |
| マイグレーション未反映 | `list_receipt_cleanup_candidates failed` に `PGRST202` や `42883`（関数が存在しない） | #183 のマイグレーションが本番に反映されているかを確認する。反映されるまで、導入の手順の 1 に戻す |
| 空の secret・変数 | `SUPABASE_URL (variable) or SUPABASE_SERVICE_ROLE_KEY (secret) is empty or missing` | `receipt-cleanup` Environment に設定する |
| Storage の削除の失敗 | `storage remove failed`。`failed=` が 1 以上 | 一時的な障害なら翌日に自動で再試行される。数日続くときは、システム担当が Supabase の Storage の状態を確認する |
| 1 回の上限に達した | ログの `capped=true`（失敗ではない） | 翌日以降に残りが処理される。何日も続くときは、アップロードが異常に増えていないかをシステム担当が確認する |

### 60 日で定期実行が止まったとき

2 節と同じ仕組みで、60 日間リポジトリに動きがないと、GitHub が定期実行を自動で無効にする。無効になると何も実行されず、気付けるのはこのチェックの down だけである。

1. Actions タブ → Receipt cleanup → 無効になっていれば、Enable workflow を押す。
2. Run workflow で、`main` に対して手動実行する。
3. 成功したことと、Healthchecks のチェックが up に戻ったことを確認する。

### 削除したファイルは戻せるか

削除したファイルは、Supabase の Storage からは戻せない。ただし、対象は一度も添付されなかったファイルだけである。添付済みのファイルは削除されない。B2 の複製は「追加のみ」なので、削除の前に週次バックアップが動いていれば、そのファイルは B2 に残る（[backup-restore.md](backup-restore.md)）。発行から 24 時間で削除するため、B2 に入らないものもある。削除されたファイルは再び添付できない（削除の記録が残り、DB のトリガーが拒否する）。同じ領収書は、アップロードし直す。
