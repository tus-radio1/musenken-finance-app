import "server-only";

import type { createAdminClient } from "@/utils/supabase/server";
import { evaluatePasswordChangeState } from "@/lib/password-policy";
import { reportError } from "@/lib/report-error";

type AdminClient = ReturnType<typeof createAdminClient>;

/** 部員管理画面に表示する「パスワード未変更」の状態 */
export type PendingPasswordChange = {
  expiresAt: string | null;
  expired: boolean;
};

const LIST_USERS_PER_PAGE = 1000;
// 想定外に多いページ数でループし続けないための上限
const LIST_USERS_MAX_PAGES = 20;

/**
 * パスワード変更が済んでいないユーザーを Auth の app_metadata から集める。
 *
 * service role の管理 API を使うので、呼び出し側で部員管理の権限を確認してから
 * 使うこと。取得に失敗した場合は null を返す（画面はバッジなしで表示を続ける）。
 */
export async function fetchPendingPasswordChanges(
  admin: AdminClient,
  now: Date,
): Promise<Map<string, PendingPasswordChange> | null> {
  const pending = new Map<string, PendingPasswordChange>();

  for (let page = 1; page <= LIST_USERS_MAX_PAGES; page++) {
    const { data, error } = await admin.auth.admin.listUsers({
      page,
      perPage: LIST_USERS_PER_PAGE,
    });
    if (error) {
      reportError(error, "fetchPendingPasswordChanges listUsers error");
      return null;
    }

    for (const user of data.users) {
      const state = evaluatePasswordChangeState(user.app_metadata, now);
      if (state.status === "ok") continue;
      pending.set(user.id, {
        expiresAt: state.expiresAt,
        expired: state.status === "expired",
      });
    }

    if (data.users.length < LIST_USERS_PER_PAGE) return pending;
  }

  reportError(new Error("Too many users to list"), "fetchPendingPasswordChanges");
  return null;
}
