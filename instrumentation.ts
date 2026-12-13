import * as Sentry from "@sentry/nextjs";
import { sentryOptions } from "@/lib/sentry-options";

/**
 * サーバー側（Node.js / Edge）の Sentry 初期化。DSN が無い環境では何もしない。
 */
export function register(): void {
  if (!sentryOptions.dsn) return;
  if (process.env.NEXT_RUNTIME === "nodejs") {
    Sentry.init({
      ...sentryOptions,
      // Next.js が入れる http 連携を、セッション送信だけ止めて入れ直す（エラーだけを送る方針）。
      integrations: (defaults) => [
        ...sentryOptions.integrations(defaults).filter((integration) => integration.name !== "Http"),
        Sentry.httpIntegration({ disableIncomingRequestSpans: true, sessions: false }),
      ],
    });
    return;
  }
  if (process.env.NEXT_RUNTIME === "edge") {
    Sentry.init(sentryOptions);
  }
}

// RSC・Route Handler・Server Action で投げられたエラーを Sentry へ送る。
export const onRequestError = Sentry.captureRequestError;
