import * as Sentry from "@sentry/nextjs";
import { sentryOptions } from "@/lib/sentry-options";

// ブラウザ側の Sentry 初期化。DSN が無い環境では SDK を有効にしない。
if (sentryOptions.dsn) {
  Sentry.init(sentryOptions);
}

export const onRouterTransitionStart = Sentry.captureRouterTransitionStart;
