/**
 * ユーザーアカウント関連のユーティリティ。
 *
 * 学籍番号(7桁)を起点にメールアドレス・初期パスワード・入学年度を導出する。
 * Supabase Auth (GoTrue) のユーザー作成・メタデータ参照もここで抽象化する。
 */

import { randomBytes } from "crypto";
import { z } from "zod";

export const createUserSchema = z.object({
  name: z.string().min(1, "氏名は必須です"),
  student_number: z.string().regex(/^\d{7}$/, "学籍番号は7桁の数字です"),
  grade: z
    .number({ error: "学年は数値で入力してください" })
    .int()
    .min(1)
    .max(4),
  useCampusEmail: z.boolean().default(true),
});

export type CreateUserInput = z.infer<typeof createUserSchema>;

// 学籍番号から入学年度の下二桁を抽出（3-4桁目）
export function deriveEntryYearYY(studentNumber: string): string {
  if (!/^\d{7}$/.test(studentNumber))
    throw new Error("学籍番号は7桁の数字です");
  return studentNumber.slice(2, 4);
}

export function deriveInitialPassword(studentNumber: string): string {
  const yy = deriveEntryYearYY(studentNumber);
  return `${yy}rc${studentNumber}`;
}

export function generateSecurePassword(): string {
  return randomBytes(12).toString("base64url").slice(0, 16);
}

export function deriveEmail(studentNumber: string, useCampusEmail: boolean) {
  if (useCampusEmail) return `${studentNumber}@ed.tus.ac.jp`;
  return `${studentNumber}@no-mail.local`;
}

// Emails minted from a student number (see deriveEmail). Accounts with any other
// email (e.g. the accounting system user) are never rewritten.
const STUDENT_ACCOUNT_EMAIL = /^\d{7}@(ed\.tus\.ac\.jp|no-mail\.local)$/i;

export type LoginEmailSync =
  | { change: false }
  | { change: true; email: string };

/**
 * Decide whether the Auth login email must be rewritten so it matches
 * `studentNumber`. Desired-state: compares the current Auth email with the
 * derived one, so an already-drifted account is healed by a plain re-save.
 */
export function planLoginEmailSync(
  currentEmail: string | null | undefined,
  studentNumber: string,
): LoginEmailSync {
  if (!currentEmail) return { change: false };
  const target = deriveEmail(studentNumber, true);
  if (currentEmail.toLowerCase() === target) return { change: false };
  if (!STUDENT_ACCOUNT_EMAIL.test(currentEmail)) return { change: false };
  return { change: true, email: target };
}

export function extractStudentNumberFromUser(
  user: {
    user_metadata?: Record<string, unknown> | null;
    email?: string | null;
  } | null
): string | null {
  const meta = user?.user_metadata as { student_number?: unknown } | undefined;
  const metaNumber = meta?.student_number;
  if (typeof metaNumber === "string" && /^\d{7}$/.test(metaNumber)) {
    return metaNumber;
  }
  const email = user?.email ?? "";
  const match = typeof email === "string" ? email.match(/^(\d{7})@/) : null;
  return match ? match[1] : null;
}

