/**
 * 想定外の失敗を Sentry へ送りつつ、従来どおり console.error にも残す。
 *
 * Server Action やデータ取得は、失敗を握りつぶして通常の戻り値に変えることが多く、
 * その場合は onRequestError に届かない。そうした catch 箇所から呼ぶ。
 * DSN が無ければ SDK が無効なので、Sentry への送信は何も起きない。
 *
 * 入力検証の失敗や、画面側でメッセージにして返す想定内の結果には使わない。
 */

import * as Sentry from "@sentry/nextjs";

const CONTEXT_TAG = "error_context";

type ErrorLike = { message?: unknown; code?: unknown };

/**
 * Error インスタンスはそのまま渡す。それ以外（素のオブジェクトや文字列）は、
 * 送信してよい message と code だけを使った Error に作り直す。
 * details / hint には行の値（学籍番号や氏名）が入りうるため引き継がない。
 */
function toCapturedError(error: unknown, context: string): Error {
  if (error instanceof Error) return error;
  if (typeof error === "string") return new Error(`${context}: ${error}`);
  if (error !== null && typeof error === "object") {
    const { message, code } = error as ErrorLike;
    const parts = [
      typeof code === "string" ? code : undefined,
      typeof message === "string" ? message : undefined,
    ].filter((part): part is string => Boolean(part));
    if (parts.length > 0) return new Error(`${context}: ${parts.join(" ")}`);
  }
  return new Error(`${context}: unexpected failure`);
}

/** Sentry にだけ送る。ログは呼び出し側で出している箇所（想定内の結果と混在する分岐）で使う。 */
export function captureError(error: unknown, context: string): void {
  Sentry.captureException(toCapturedError(error, context), {
    tags: { [CONTEXT_TAG]: context },
  });
}

/**
 * console.error と Sentry 送信をまとめて行う。
 * `logDetails` は console にだけ出し、Sentry へは送らない。
 */
export function reportError(
  error: unknown,
  context: string,
  logDetails?: Record<string, unknown>,
): void {
  if (logDetails) {
    console.error(`[${context}]`, error, logDetails);
  } else {
    console.error(`[${context}]`, error);
  }
  captureError(error, context);
}

/**
 * error.tsx / global-error.tsx 用。`digest` があるエラーはサーバーで起きたもので、
 * onRequestError がすでに Sentry へ送っている（ブラウザに届くのは内容を伏せた複製）。
 * 二重に送って枠を使わないよう、その場合はログだけ残す。
 */
export function reportBoundaryError(
  error: Error & { digest?: string },
  context: string,
): void {
  if (error.digest) {
    console.error(`[${context}]`, error);
    return;
  }
  reportError(error, context);
}
