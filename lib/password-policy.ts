/**
 * 初期パスワード・再発行パスワードの変更強制に関する純粋ロジック。
 *
 * フラグは Supabase Auth の app_metadata に保存する（本人は書き換えられない）。
 * - must_change_password: true のときパスワード変更が必要
 * - temp_password_expires_at: 一時パスワードの有効期限（ISO 8601）
 *
 * ここには副作用のない関数だけを置き、Auth への読み書きは呼び出し側で行う。
 */

export const INITIAL_PASSWORD_VALID_DAYS = 14;
export const REISSUED_PASSWORD_VALID_DAYS = 7;

const MS_PER_DAY = 24 * 60 * 60 * 1000;

export const TEMP_PASSWORD_EXPIRED_ERROR =
  "初期パスワードの有効期限が切れています。部員管理の権限者にパスワードの再発行を依頼してください。";

/** /login?reason=... で期限切れを伝えるためのクエリ値 */
export const TEMP_PASSWORD_EXPIRED_REASON = "temp_password_expired";

/** パスワード変更が完了するまでアクセスできるページ */
export const PASSWORD_CHANGE_PATH = "/settings";

export type TempPasswordFlags = {
  must_change_password: true;
  temp_password_expires_at: string;
};

/** app_metadata のキーを null にすると GoTrue はそのキーを削除する */
export const CLEARED_PASSWORD_FLAGS = {
  must_change_password: null,
  temp_password_expires_at: null,
} as const;

export type PasswordChangeState =
  | { status: "ok" }
  | { status: "must_change"; expiresAt: string }
  | { status: "expired"; expiresAt: string | null };

export function computeTempPasswordExpiry(now: Date, validDays: number): string {
  return new Date(now.getTime() + validDays * MS_PER_DAY).toISOString();
}

export function buildTempPasswordFlags(
  now: Date,
  validDays: number,
): TempPasswordFlags {
  return {
    must_change_password: true,
    temp_password_expires_at: computeTempPasswordExpiry(now, validDays),
  };
}

function parseExpiry(value: unknown): Date | null {
  if (typeof value !== "string" || value.trim() === "") return null;
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? null : parsed;
}

/**
 * app_metadata からパスワード変更の要否を判定する。
 *
 * - must_change_password が厳密に true のときだけ対象とする。
 * - 期限ちょうど（now === 期限）は期限切れとして扱う。
 * - 対象なのに期限が欠けている・読めない場合は期限切れとして扱う（fail closed）。
 *   推測できる一時パスワードを期限なしで使わせないため。
 */
export function evaluatePasswordChangeState(
  appMetadata: Record<string, unknown> | null | undefined,
  now: Date,
): PasswordChangeState {
  if (!appMetadata || appMetadata.must_change_password !== true) {
    return { status: "ok" };
  }
  const expiry = parseExpiry(appMetadata.temp_password_expires_at);
  if (!expiry) return { status: "expired", expiresAt: null };
  const expiresAt = expiry.toISOString();
  if (now.getTime() >= expiry.getTime()) {
    return { status: "expired", expiresAt };
  }
  return { status: "must_change", expiresAt };
}

/** パスワード変更が必要なユーザーでもアクセスを許可するパスか */
export function isPasswordChangeAllowedPath(pathname: string): boolean {
  return (
    pathname === PASSWORD_CHANGE_PATH ||
    pathname.startsWith(`${PASSWORD_CHANGE_PATH}/`)
  );
}

const EXPIRY_FORMATTER = new Intl.DateTimeFormat("ja-JP", {
  timeZone: "Asia/Tokyo",
  year: "numeric",
  month: "2-digit",
  day: "2-digit",
  hour: "2-digit",
  minute: "2-digit",
  hour12: false,
});

/** 有効期限を JST の「YYYY/MM/DD HH:mm」で表示する（読めない値は空文字） */
export function formatTempPasswordExpiry(expiresAt: string | null | undefined): string {
  const expiry = parseExpiry(expiresAt);
  return expiry ? EXPIRY_FORMATTER.format(expiry) : "";
}
