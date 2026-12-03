import { cache } from "react";
import { createClient } from "@/utils/supabase/server";
import { extractStudentNumberFromUser } from "@/lib/account";
import { evaluatePasswordChangeState } from "@/lib/password-policy";
import { getUserRoleAccess, requireRoleAccess } from "@/lib/roles/access";
import type { RoleAccessContext } from "@/lib/roles/types";
import {
  AUTH_REQUIRED_ERROR,
  PASSWORD_CHANGE_REQUIRED_ERROR,
  type AuthContext,
  type AuthContextError,
  type AuthContextResult,
  type SupabaseServerClient,
} from "./types";

export type ResolveAuthOptions = {
  supabase?: SupabaseServerClient;
  /**
   * 初期・再発行パスワードのまま（変更が必要）のユーザーも通すか。
   * 既定では拒否する: proxy.ts のリダイレクトはページ単位なので、Server Action や
   * API を直接呼ばれても変更前に通常の操作ができないよう、ここでも確認する。
   * 描画用の getCurrentUser() とログアウトだけが true を渡す。
   */
  allowPendingPasswordChange?: boolean;
};

export async function resolveAuthContext(
  options?: ResolveAuthOptions,
): Promise<AuthContextResult> {
  const supabase = options?.supabase ?? (await createClient());
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) {
    return { ok: false, error: AUTH_REQUIRED_ERROR };
  }

  // getUser() は Auth サーバーから最新の app_metadata を返す
  if (
    !options?.allowPendingPasswordChange &&
    evaluatePasswordChangeState(user.app_metadata, new Date()).status !== "ok"
  ) {
    return { ok: false, error: PASSWORD_CHANGE_REQUIRED_ERROR };
  }

  const studentNumber = extractStudentNumberFromUser(user);

  return {
    ok: true,
    context: {
      supabase,
      user,
      userId: user.id,
      profileId: user.id,
      studentNumber,
    },
  };
}

export const ROLE_LOOKUP_ERROR = "権限情報の取得に失敗しました";

export type AuthWithRolesResult =
  | { ok: true; context: AuthContext; access: RoleAccessContext }
  | { ok: false; error: AuthContextError | typeof ROLE_LOOKUP_ERROR };

export async function resolveAuthWithRoles(
  options?: ResolveAuthOptions,
): Promise<AuthWithRolesResult> {
  const authResult = await resolveAuthContext(options);
  if (!authResult.ok) return authResult;
  const roleResult = await getUserRoleAccess(authResult.context);
  if (!roleResult.ok) return { ok: false, error: ROLE_LOOKUP_ERROR };
  return { ok: true, context: authResult.context, access: roleResult.access };
}

/** Server render only: React discards these snapshots after each request.
 * Server Actions keep using the uncached resolveAuth* functions above.
 * パスワード変更が必要なユーザーのページ表示は proxy.ts が /settings に限定する。
 */
export const getCurrentUser = cache(async (): Promise<AuthContext | null> => {
  const result = await resolveAuthContext({ allowPendingPasswordChange: true });
  return result.ok ? result.context : null;
});

export const getCurrentRoles = cache(async (): Promise<RoleAccessContext> => {
  const auth = await getCurrentUser();
  if (!auth) throw new Error("Authentication required");
  return requireRoleAccess(auth);
});
