# バックアップと復元

Supabase の本番プロジェクトの DB と領収書（Storage の `receipts` バケット）を、週 1 回、暗号化して Backblaze B2 に複製する。この文書は、その方針・準備・復元の手順を定める。監視の手順は [monitoring.md](monitoring.md) にある。

仕組みの導入状況は [README.md](README.md) を参照する。

## 1. 前提: Free プランの実態

本番・staging とも Supabase は Free プランである（2026-12-11 に確認）。

- 自動バックアップも PITR（任意時点への復元）もない。以前の `docs/operations/backup-strategy.md` にあった「日次バックアップ（全プランで利用可能）」は誤りである。
- Supabase は、Free では `supabase db dump` で定期的に書き出すよう勧めている。この手順書はそれに従う。
- Supabase のバックアップは Storage のファイルを含まない。Pro に上げても領収書の複製は別に必要になる。
- Free プロジェクトは、約 1 週間使われないと一時停止する。何を「使われた」と数えるかの公式の定義は確認できていない（要確認。毎週のバックアップが数えられるかは事前に検証できない）。dashboard の閲覧と実際のアプリへのアクセスは数えられるとされている。

### 一時停止からの再開

停止中は、アプリ・年度切替の cron・バックアップのすべてが止まる。

1. 停止の前に、Supabase から部の Gmail へ警告メールが届く（準備 S9 で届くようにする）。届いたら、dashboard にログインして使う。
2. 停止した場合は、Supabase の dashboard で対象プロジェクトを開き、再開（Restore project）を押す。
3. 再開後、アプリの画面が開くことと、ログインできることを確認する。
4. 年度切替は日付で判定するので、4/1 をまたいで停止していても、再開後の次の 0:00（JST）に切り替わる。停止の検知は [monitoring.md](monitoring.md) を参照する。
5. 3 月下旬に、dashboard を 1 回開いておく。春休みは利用が減り、年度切替の直前に停止する危険が最も高い。

## 2. 何を保存するか

### 保存するもの

| 対象 | 内容 | 保存の形 |
| --- | --- | --- |
| DB（4 ファイル） | `roles.sql`（ロール）、`schema.sql`（スキーマ）、`data.sql`（`auth`・`public`・`private`・`storage` のメタデータなどのデータ）、`migrations.sql`（`supabase_migrations` のスキーマとデータ。マイグレーション履歴） | gzip 圧縮のうえ、`age` で暗号化 |
| 領収書の一覧 | その回に存在した領収書の名前の一覧 | gzip 圧縮のうえ、`age` で暗号化（`receipts-inventory.txt.gz.age`） |
| 領収書の本体 | `receipts` バケットのファイル | `rclone crypt` で、ファイル名ごと暗号化して追加コピー |
| 検証用の情報 | `SHA256SUMS`、`MANIFEST`（実行日時、git の sha、CLI のバージョン、各ファイルのサイズと `COPY` の件数。データ自体は含まない）、完了の印の `COMPLETE` | 平文 |

領収書は「追加のみ」でコピーする。本番で領収書を削除しても、B2 の複製には伝えない。Issue #183 の日次清掃（[monitoring.md](monitoring.md#6-receipt-cleanup-daily)）が、添付されなかったアップロードを本番の Storage から削除しても同じである。削除の前に週次バックアップが動いていれば、そのファイルは B2 に残る。発行から 24 時間で削除するため、B2 に入らないものもある。いずれも一度も添付されなかったファイルなので、復元の対象には含まれない。

### 保存しないもの

次は DB の dump に入らないため、別に再作成する手順が要る（復元手順の最後に書く）。

- Supabase Vault の secret（年度切替の通知 URL など）
- pg_cron のジョブの設定（マイグレーションを流し直せば再作成できる）
- Auth・API・Storage の設定（dashboard 側の設定）。`supabase/config.toml` はホスト側に同期されないため、ここは手動で確認し直す
- Vercel の環境変数
- GitHub の Environment の secret

## 3. 頻度・保持・保存先

| 項目 | 内容 |
| --- | --- |
| 頻度 | 毎週月曜 03:17（JST）。GitHub Actions の cron `17 18 * * 0`（UTC）。手動実行もできる。GitHub の定期実行は遅れることがある（2026-12-14 の初回は 03:17 の予定が 16:59 に始まった）。Healthchecks.io の猶予は 1 日なので、それより遅れると down の通知が来る |
| DB の保持 | 見える世代で 12 週分（約 84 日）。B2 の lifecycle の設定で、アップロードから 84 日で非表示にし、さらに 30 日後に削除する。日数で数えるため、実行が飛んだり手動で増えたりすると、ちょうど 12 世代にはならない |
| 領収書の保持 | 無期限。追加のみで、削除は反映しない（日次清掃で削除した未添付のアップロードも、B2 の複製には影響しない） |
| 保存先 | Backblaze B2 の private バケット 1 つ |

### B2 のバケットの構成

| パス | 内容 |
| --- | --- |
| `db/<日付>-<run_id>-<試行番号>/` | 1 回分の DB のバックアップ。中に 4 つの `*.sql.gz.age`、`receipts-inventory.txt.gz.age`、`SHA256SUMS`、`MANIFEST` が入る。最後に `COMPLETE` を置く |
| `receipts/` | 領収書の本体。ファイル名もディレクトリ名も暗号化される |

`COMPLETE` があり、`sha256sum -c SHA256SUMS` が通るディレクトリだけを、復元の候補にする。再実行すると新しい `<試行番号>` のディレクトリができるため、途中までのアップロードとは衝突しない。

## 4. 暗号化と鍵

| 鍵 | 役割 | 置き場所 |
| --- | --- | --- |
| `age` の公開鍵 | DB の dump の暗号化 | GitHub の `backup` Environment の variable `BACKUP_AGE_RECIPIENT`。公開鍵なので秘密ではない |
| `age` の秘密鍵 | DB の dump の復号 | Box のみ |
| `rclone crypt` のパスフレーズ 2 つ | 領収書のファイル名と中身の暗号化・復号 | 難読化した形を GitHub の secret（`BACKUP_RCLONE_CRYPT_PASSWORD`、`BACKUP_RCLONE_CRYPT_PASSWORD2`）に、元の形を Box に置く |

- 鍵は、部のパスワード類を保管している Box に置く。**Box のアカウントには 2 段階認証を必ず設定する。**
- CI には `age` の公開鍵だけを置く。CI の secret が漏れても、DB の dump は読まれない。
- **`age` の秘密鍵か `rclone crypt` のパスフレーズを失うと、バックアップは復元できない。** Box のアクセス権を持つ人を、会計担当の 2 人以上にする。
- Box には、次のものも置く: `rclone crypt` の設定（`filename_encryption=standard`、`directory_name_encryption=true`）、各外部サービスのリカバリーコード。
- 鍵を作ったローカルのファイルは、Box に保管したあとで削除する。

### 鍵の入れ替え

- **`age` の鍵**: 新しい鍵を作り、`BACKUP_AGE_RECIPIENT` を新しい公開鍵に変える。古い世代は古い秘密鍵でしか開けないため、古い秘密鍵は、その鍵で暗号化した世代が保持期間（約 84 日 + 30 日）を過ぎて消えるまで Box に残す。
- **`rclone crypt` のパスフレーズ**: 変えると、既存の `receipts/` を読めなくなる。変えたい場合は、先に復元して再暗号化する計画を立ててから行う。通常は変えない。
- **Supabase の S3 キーと B2 のキー**: 作り直して、`backup` Environment の secret を更新し、古いキーを失効させる。DB のパスワードを変えたときは、`backup` Environment の `BACKUP_DB_URL` と、`production` Environment の `SUPABASE_DB_PASSWORD` の両方を更新する。

## 5. アカウントの名義

- B2（Backblaze）・Healthchecks.io・Sentry のアカウントは、すべて部の Gmail で作る。個人の名義で作らない。
- 通知は部の Gmail に届く。メールの確認担当を決めておく。
- 費用は 0 円で進める。B2 の使用量の上限は、無料枠に合わせて設定する（準備 S2）。上限に達すると、アップロードが失敗してバックアップが `/fail` になり、通知が来る。

## 6. 外部サービスの準備

部の Gmail で行う。右端の列は、その手順が済んでいないと完了できない作業を示す。この表にも文書にも値は書かない。

**本番への書き込みになる S6・S7 は、実行前に必ず承認を得る。**

| # | 内容 | 済んでいないと完了できない作業 |
| --- | --- | --- |
| S1 | 鍵を作る（下記） | 週次のバックアップ用ワークフローの本番での初回実行 |
| S2 | Backblaze B2 の準備（下記） | 同上 |
| S3 | Supabase 本番の S3 キーと、Session pooler の接続 URI を用意する | 同上 |
| S4 | GitHub に `backup` Environment を作る | 同上 |
| S5 | Healthchecks.io の 2 つのチェックを作る（[monitoring.md](monitoring.md)） | 週次のバックアップの初回実行と、年度切替の通知の確認 |
| S6 | **本番の Vault に ping URL を登録する（本番への書き込み。承認が必要）** | 年度切替の通知の確認（年度切替の PR が本番に入ったあと） |
| S7 | **本番の Vault の不要な secret を削除する（本番への書き込み。承認が必要）** | なし（掃除） |
| S8 | Sentry と Vercel の環境変数 | Sentry の有効化 |
| S9 | Supabase の organization に部の Gmail を入れ、停止予告のメールを受け取れるようにする | 一時停止の予告メールを受け取るため、早めに行う |

**S1 鍵**

1. `age-keygen -o musenken-backup-age.key` で鍵を作る。標準出力に出る公開鍵（`age1...`）を控える。
2. `rclone crypt` 用に、ランダムなパスフレーズを 2 つ作る（例: `openssl rand -base64 32`）。シェルの履歴に残らないよう、`read -s` で入力する。`rclone obscure` で難読化した形も作る。
3. 秘密鍵のファイル、パスフレーズ 2 つの元の形、`rclone crypt` の設定、各アカウントのリカバリーコードを Box に入れる。ローカルの鍵のファイルは削除する。

**S2 Backblaze B2**

1. 部の Gmail で登録する（カード不要）。2 段階認証を有効にする。
2. **private** のバケットを作る。SSE-B2 の暗号化を有効にし、**作成時に** Object Lock を有効にする。既定の保持は Governance で 30 日にする（既定の保持は、バケット作成時に Object Lock を有効にしないと設定できない）。
3. Lifecycle を、`db/` は「84 日で非表示、さらに 30 日で削除」、`receipts/` は「永久に保持」にする。どちらも、未完了のアップロードは 7 日で取り消す。
4. Caps & Alerts で、保存量と取引の上限を無料枠に合わせる。保存量が 10 GB の 75 % に達したときのメール通知も設定する（非表示の世代と未完了のアップロードも保存量に数えられる）。
5. CI 用のキーを B2 CLI で作る。権限は `listBuckets,listFiles,writeFiles` だけにする。`deleteFiles`・`readFiles`・`bypassGovernance`・`writeFileRetentions` は付けない。キー名は `musenken-backup-ci`。作成後に `b2 account clear` を実行する。
   - 最小の権限で rclone が動くかは、最初の実行で初めて分かる（要確認。週次のバックアップの PR の最初の実行で確認する）。失敗しても、自動で権限を広げない。`deleteFiles` は付けない。`readFiles` を足すかは、計画の見直しと承認が必要になる。
   - `writeFiles` では、ファイルを「非表示」にできる。Object Lock と lifecycle の設定が、非表示にされても戻せるようにしている。
6. 復元用のキー（`listBuckets,listFiles,readFiles`）は、復元のときだけ作り、終わったら削除する。B2 の Web 画面の Application Keys で、対象をこのバケットだけ、Type of Access を Read Only、Duration を `86400`（24 時間で失効）にして作れば、マスターキーは要らない（2026-12-14 の復元テストで確認）。Read Only には、共有リンクの作成などの読み取り系の権限も付くが、復元が終わったら削除するので許容する。keyID は `00` で始まる 25 文字、applicationKey は `K` で始まる 31 文字で、applicationKey は作成直後の画面にしか表示されない。

**S3 Supabase 本番**

- Storage の S3 Configuration で、S3 接続が有効か確認する。Free プランで S3 接続が使えるかは、公式の記載を確認できていない（要確認。最初の実行で確認する。使えない場合は、スクリプトによる別の方法を新しい決定として検討する）。
- Endpoint と Region を控え、アクセスキー（`github-backup`）を作る。このキーは全バケットの読み書き・削除ができ、RLS を通らない。`backup` Environment の外に出さない。
- Database の Connect から **Session pooler** の接続 URI を控える（GitHub のランナーは IPv6 を使えないため）。パスワードは URL エンコードする。

**S4 GitHub の `backup` Environment**

Settings → Environments で作る。Deployment branches は `main` のみ。Required reviewers は付けない（定期実行が無人で動くため）。

| 種類 | 名前 | 値の出どころ |
| --- | --- | --- |
| secret | `BACKUP_DB_URL` | S3 の Session pooler URI |
| secret | `BACKUP_S3_ACCESS_KEY_ID` | S3 |
| secret | `BACKUP_S3_SECRET_ACCESS_KEY` | S3 |
| secret | `BACKUP_B2_KEY_ID` | S2 の手順 5 |
| secret | `BACKUP_B2_APPLICATION_KEY` | S2 の手順 5 |
| secret | `BACKUP_RCLONE_CRYPT_PASSWORD` | S1（難読化した形） |
| secret | `BACKUP_RCLONE_CRYPT_PASSWORD2` | S1（難読化した形） |
| secret | `HEALTHCHECKS_BACKUP_PING_URL` | S5 |
| variable | `BACKUP_AGE_RECIPIENT` | S1 の公開鍵 |
| variable | `BACKUP_B2_BUCKET` | S2 |
| variable | `BACKUP_S3_ENDPOINT` | S3 |
| variable | `BACKUP_S3_REGION` | S3 |

準備が済んだら、`main` で Actions の Backup を手動実行し、B2 に `db/<日付>-<run>/` と暗号化された名前の `receipts/` ができたことと、ログに件数しか出ていないことを確認する。

**S6・S7（Vault）** の手順は [monitoring.md](monitoring.md) に書く。本番の SQL Editor で行う書き込みなので、承認を得てから実行する。

**S8** は [monitoring.md](monitoring.md)、**S9** は上の表のとおり。

## 7. 復元の手順

### 共通の準備

1. Box から `age` の秘密鍵と `rclone crypt` のパスフレーズを取り出す。
2. 復元用の B2 キーを作る（S2 の手順 6）。
3. rclone の接続は、`scripts/backup/rclone-env.sh` と同じく、環境変数で組み立てる。設定ファイルは作らない。
4. `psql` は、Supabase の DB コンテナの中のものを使う（`docker exec -i supabase_db_<project> psql ...`）。dump に `\restrict` が含まれ、`psql` 17.6 以上が要るためである。ファイルは `docker cp` でコンテナに入れてから `-f` で渡す（`--single-transaction` は標準入力では効かない）。
5. 秘密の値（B2 のキー、`age` の秘密鍵、パスフレーズ）は、`read -rsp` で端末の変数に読み込んで使い、ファイルにもシェルの履歴にも残さない。`age` には `age -d -i <(printf '%s\n' "$KEY")` の形で渡し、`rclone crypt` のパスフレーズは `rclone obscure -`（標準入力から読む）で難読化してから環境変数に入れる。作業が終わったら、その端末を閉じる。
6. `core.autocrlf=true` の作業ツリー（Windows の Git の設定を引き継いだ WSL を含む）では、`scripts/backup/*.sh` の改行が CRLF になり、`/usr/bin/env: 'bash\r'` で動かない。`tr -d '\r'` で LF に直したコピーを使うか、WSL の中で clone した作業ツリーを使う。
7. 復号した平文は、本人だけが読める作業用のディレクトリ（`chmod 700`）に置き、終わったら `shred -u` で消してからディレクトリを削除する。

### DB をローカルに復元する（四半期のテストと同じ手順）

1. B2 から、`COMPLETE` がある最新の `db/<日付>-<run_id>-<試行番号>/` を `./restore/` にコピーする（rclone か B2 の Web 画面）。`sha256sum -c SHA256SUMS` が通ることを確認する。
2. `age -d -i <鍵> X.sql.gz.age | gunzip > X.sql` で、`roles`・`schema`・`data`・`migrations` の 4 つを復号する。
3. 作業用のディレクトリで `supabase init` を実行し、`config.toml` のポートを変える（または開発用のスタックを止める）。CLI 3.6.0 で `supabase start` を実行する。マイグレーションは置かないので、Supabase 自身のスキーマだけができる。
4. 次の順に流す。`migrations.sql` は、`supabase_migrations` のテーブルを作ってから読み込む。

   ```bash
   psql --single-transaction -v ON_ERROR_STOP=1 \
     -f roles.sql -f schema.sql \
     -c 'SET session_replication_role = replica' \
     -f data.sql -f migrations.sql
   ```

   Supabase の手順書にある既知の修正として、エラーになる場合は `schema.sql` の `ALTER ... OWNER TO "supabase_admin"` と、`roles.sql` の `GRANT postgres TO cli_login_postgres` の行をコメントアウトする（2026-12-14 のテストでは不要だった）。
5. 確認する。`MANIFEST` の `copy_rows` にあるすべてのテーブルで、行数が一致すること（`transactions`・`fiscal_years`・`auth.users`・`storage.objects` は必ず見る）。ローカルのアプリを作業用のスタックに向け、本番と同じ学籍番号とパスワードでログインし、現行年度の出納帳が開くこと。アプリは開発用と別のポートで動かす（例: `NEXT_PUBLIC_SUPABASE_URL` などを `supabase status -o env` の値にして `npx next dev -p 3110`）。
6. dump に入らないものを作り直す: cron のジョブ（最新の年度切替のスケジュール用の `DO` ブロックを流す）、Vault の secret、Auth と Storage の設定。**復元テストでは作り直さない。** dump には `cron.job` も `vault.secrets` も入っていないので、作業用のスタックから本番の Healthchecks.io へ ping が飛ぶことはない（流し込んだあとに、両方が 0 行であることを確かめる）。

#### Auth と Storage のスキーマの差（2026-12-14 に確認）

本番の `auth` と `storage` は、CLI 2.120.0 が起動するローカルの Auth（GoTrue v2.197.0）と Storage より新しい。そのため、`data.sql` に、ローカルに無い列やテーブルへの `COPY` が入り、`column "..." of relation "..." does not exist` で止まる（`--single-transaction` なので全体が取り消され、途中までのデータは残らない）。2026-12-14 に差があったのは次の 5 つで、どれも本番の行数は 0 だった。

- `auth.custom_oauth_providers`、`auth.one_time_tokens`、`auth.saml_providers`（列の追加）
- `storage.bucket_lifecycle_states`、`storage.lifecycle_abandoned_artifacts`（テーブルごと無い）

対処:

1. `data.sql` の `COPY "<schema>"."<table>" (<列>) FROM stdin;` の行（列の名前だけで、データは含まない）と、作業用のスタックの `information_schema.columns` を比べ、ローカルに無い列やテーブルを洗い出す。
2. 差のあるテーブルが、`MANIFEST` ですべて 0 行なら、その `COPY` のブロック（`COPY` の行から `\.` の行まで）だけを除いた `data.sql` を作って流す。除く前に、ブロックの中が本当に 0 行かを確かめる。
3. 行のあるテーブルに差がある場合は、ブロックを除かない（データを失う）。本番に近いバージョンの CLI で作業用のスタックを作り直す。

行のある `auth.users`・`auth.identities`・`auth.sessions`・`auth.refresh_tokens`・`storage.buckets`・`storage.objects` には差がなく、そのまま戻せた。本番の Auth と Storage は自動で更新されるので、差のあるテーブルは毎回変わりうる。毎回 1. から確かめる。

### 領収書を復元する

DB を復元した時点で、`storage.objects` には行（メタデータ）だけがあり、ファイルの本体はない。そのため、**復元では `--ignore-existing` を使わない**（存在するものとして飛ばされ、本体が入らない）。

1. その世代の `receipts-inventory.txt.gz.age` を復号する。一覧の名前がすべて `rclone lsf -R RECEIPTS:`（`RECEIPTS` は B2 上の暗号化された `receipts/`）に存在することを確認する（名前の集合で比べる。件数だけでは、別の集合でも一致してしまう）。
2. 四半期のテスト: 復元した `transactions` が参照する領収書を 3〜5 件選ぶ（形式が違うものを混ぜる）。B2 から復号してローカルに取り出し、サイズと MD5 が、復元した `storage.objects` の `metadata` の `size` と `eTag`（本番が記録した値）と一致することを確かめる。次に、`rclone copy --files-from <一覧> --ignore-times <ローカルの取り出し先> LOCAL_S3:receipts` で作業用のスタックのバケットに入れ（接続情報は `supabase status -o env`）、読み戻した SHA-256 が一致することを確かめる。最後に、ローカルのアプリから、署名付き URL の経路でその領収書を開く。名前は個人に結び付きうるので、画面やログには出さず、番号で扱う。
3. 本当の障害からの復旧: DB を復元したあと、`rclone copy --ignore-times RECEIPTS: SUPA_NEW:receipts` で全件を入れる（DB が先、ファイルが後）。数件の領収書がアプリから開けることを確認するまで、復元したプロジェクトを部員から隔離する。

### 新しい Supabase プロジェクトへの復旧（災害時）

上の手順に加えて、次を行う。この手順は予行演習していない（Free で同時に動かせるプロジェクトは 2 つまでで、本番と staging で埋まっているため）。

1. 新しいプロジェクトで、必要な拡張を有効にする。
2. 新しいプロジェクトの Session pooler の URI に対して、同じ `psql` の復元を行う。
3. `supabase link` のあと、`supabase migration list` が一致することを確認する（履歴は `migrations.sql` から入る）。
4. cron と Vault を作り直す。
5. Vercel の環境変数と、GitHub の Environment の secret を、新しいプロジェクトの値に更新する。

## 8. 四半期の復元テスト

1 月・4 月・7 月・10 月に、会計担当（Box の権限を持つ人）が、ローカルの PC で行う。

チェックリスト:

- [ ] Box から鍵を取り出せた
- [ ] 復元用の B2 キーを作った
- [ ] 最新の `COMPLETE` 付きの世代を取得し、`sha256sum -c` が通った
- [ ] 4 つの dump を復号し、作業用のスタックに流せた
- [ ] 主要テーブルの行数が `MANIFEST` と一致した
- [ ] ローカルのアプリで現行年度の出納帳が開いた
- [ ] 領収書の一覧の名前がすべて B2 にあった
- [ ] 3〜5 件の領収書を、アプリから開けた（SHA-256 も一致した）
- [ ] 復元した平文のファイルを削除した
- [ ] 復元用の B2 キーを削除した

結果は、次の表に追記する。

| 実施日 | 実施者 | 使った世代 | 行数の一致 | 領収書の確認 | 問題・修正した点 |
| --- | --- | --- | --- | --- | --- |
| 2026-12-14 | システム担当（Claude Code が補助） | `db/2026-12-14-49239948586-1`（定期実行の初回） | `MANIFEST` の 50 テーブルすべて一致（本番で 0 行の 5 テーブルは除いて流した） | 一覧の 478 件がすべて B2 にあった。4 件（PDF・JPEG 2 件・WebP）のサイズと MD5 が本番の `eTag` と一致し、アプリから開けた | `auth`・`storage` のスキーマ差で 1 回目の流し込みが止まり、0 行のブロックを除いて解決（「Auth と Storage のスキーマの差」）。既知の `OWNER`・`GRANT` の修正は不要。復元用のキーは Web 画面の Read Only で作れた。スクリプトの CRLF で `bash\r` エラー |

1 回目は 2026-12-14 に行った。次は 2027 年 1 月に行う。

## 9. 代替わりのチェックリスト

- [ ] 新しい会計担当・システム担当が Box にアクセスでき、2 段階認証が有効になっている
- [ ] 古い担当者の Box のアクセスを外した
- [ ] 部の Gmail のパスワードと、2 段階認証の方法を引き継いだ
- [ ] 部の Gmail でメールを確認する担当が決まっている
- [ ] B2・Healthchecks.io・Sentry・Supabase・Vercel・GitHub の各アカウントに、新しい担当者が入れる（個人名義のアカウントがないことも確認する）
- [ ] 各サービスのリカバリーコードが Box にある
- [ ] 直近の四半期の復元テストが、新しい担当者の立ち会いで行われた
- [ ] 古い担当者が持っていた鍵・キーを入れ替えた（S1・S2・S3 の入れ替え）
- [ ] 3 月下旬の dashboard の確認など、時期の決まった作業を引き継いだ
