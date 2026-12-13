import * as Sentry from "@sentry/nextjs";
import { sentryOptions } from "@/lib/sentry-options";

/**
 * サーバー側（Node.js / Edge）の Sentry 初期化。DSN が無い環境では何もしない。
 */
export function register(): void {
  if (!sentryOptions.dsn) return;
  if (process.env.NEXT_RUNTIME === "nodejs" || process.env.NEXT_RUNTIME === "edge") {
    Sentry.init(sentryOptions);
  }
}

// RSC・Route Handler・Server Action で投げられたエラーを Sentry へ送る。
export const onRequestError = Sentry.captureRequestError;
