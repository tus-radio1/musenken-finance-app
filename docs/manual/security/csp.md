# Content Security Policy（CSP）

Issue #76 で、CSP をリクエストごとの nonce 方式に変更しました（2026-12-14）。この文書は、その仕組みと、CSP を変更するときの手順をまとめたものです。

## 仕組み

- CSP は `lib/csp.ts` の `buildContentSecurityPolicy` で組み立て、`proxy.ts` がすべてのページ応答（リダイレクトと API を含む）に付けます。`next.config.ts` では CSP を設定しません。両方で設定すると 2 つのポリシーが重なり、厳しい方の条件で遮断されるためです。
- `proxy.ts` はリクエストごとに 128 ビットの nonce を作り、リクエストヘッダーの `Content-Security-Policy` と `x-nonce` に入れて描画処理へ渡します。Next.js は描画時にこの nonce を読み取り、フレームワークのスクリプトに自動で付けます。
- `app/layout.tsx` は `x-nonce` を読み取り、next-themes（テーマ切り替えのインラインスクリプト）に渡します。リクエストヘッダーを読み取るため、すべてのページが動的レンダリングになります。nonce 方式では、静的生成されたページに nonce を付けられないためです。
- 静的ファイル（`_next/static`、画像、`favicon.ico`）には CSP を付けません。

## 主なディレクティブ

| ディレクティブ | 本番 | 開発（`npm run dev`） |
|----------------|------|------------------------|
| `script-src` | `'self' 'nonce-…' 'strict-dynamic'`（Vercel 上では `https://vercel.live` も） | 本番の内容に `'unsafe-eval'` を追加。React がサーバー側のエラーの位置をブラウザで再構成するのに使う |
| `style-src` | `'self' 'unsafe-inline'` | 同じ |
| `connect-src` | `'self'`、`https://*.supabase.co`、`wss://*.supabase.co`、`NEXT_PUBLIC_SUPABASE_URL` の origin、Sentry の送信先 | 本番の内容に、ローカル Supabase（`http://127.0.0.1:54321`）を追加 |

- `script-src` に `'unsafe-inline'` と `'unsafe-eval'` は入りません（開発時の `'unsafe-eval'` を除く）。`'strict-dynamic'` により、nonce 付きのスクリプトが読み込んだスクリプト（ページごとの JS チャンクなど）は許可されます。
- `style-src` は `'unsafe-inline'` のままです。Radix UI と sonner が要素の `style` 属性を使っており、`style` 属性は nonce では許可できないためです。`style-src` に nonce を足すと、ブラウザは `'unsafe-inline'` を無視するので、足さないでください。
- Supabase の URL が `http://` のとき（ローカルと E2E）は、Realtime 用に同じホストの `ws://` も許可します。変更前はこれが無く、ローカルでは台帳画面のリアルタイム更新が遮断されていました。本番は `https://` なので、この追加は効きません。

## 変更するとき

- 外部のスクリプトや接続先を足すときは、`lib/csp.ts` を変更し、`tests/lib/csp.test.ts` にテストを足します。外部スクリプトを `next/script` で読み込む場合は、`headers()` から `x-nonce` を読み取って `nonce` に渡します。
- E2E はすべて `e2e/test.ts` の `test` を使います。ここでは CSP 違反が 1 件でもあるとテストが失敗するので、変更で何かが遮断されていれば CI で分かります。主要画面を一通り開く確認は `e2e/csp.spec.ts` にあります。

## 既知の制約

- Vercel のプレビューに Vercel が挿入するツールバー（`vercel.live` のスクリプト）には nonce が付きません。`'strict-dynamic'` を解釈するブラウザでは、ホスト指定の `https://vercel.live` が無視されるため、プレビューではツールバーが表示されないことがあります。変更前の CSP も `frame-src` と `connect-src` で `vercel.live` を許可しておらず、ツールバーは元から完全には動いていませんでした。
- すべてのページが動的レンダリングのため、CDN でページをキャッシュできません。ログイン後のページは、元から Supabase のセッションを読むために動的レンダリングでした。
