"use server";

import { createAdminClient, createClient } from "@/utils/supabase/server";
import { revalidatePath } from "next/cache";
import {
  deriveInitialPassword,
  extractStudentNumberFromUser,
} from "@/lib/account";
import {
  CLEARED_PASSWORD_FLAGS,
  TEMP_PASSWORD_EXPIRED_ERROR,
  evaluatePasswordChangeState,
} from "@/lib/password-policy";
import {
  updateUserPasswordSchema,
  validateInput,
} from "@/lib/validations";
import { reportError } from "@/lib/report-error";

const FLAG_CLEAR_FAILED_ERROR =
  "パスワードは変更されましたが、変更状態の反映に失敗しました。時間をおいて別のパスワードでもう一度変更するか、部員管理の権限者に連絡してください";

function isInitialPassword(password: string, studentNumber: string | null): boolean {
  if (!studentNumber) return false;
  return password === deriveInitialPassword(studentNumber);
}

export async function updateUserPassword(password: string) {
  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();
  if (!user) {
    return { success: false, error: "認証が必要です" };
  }

  // getUser() の app_metadata は Auth サーバーから取得した最新値
  const passwordState = evaluatePasswordChangeState(user.app_metadata, new Date());
  // 期限切れの一時パスワードのセッションでは変更させない（再発行が必要）
  if (passwordState.status === "expired") {
    return { success: false, error: TEMP_PASSWORD_EXPIRED_ERROR };
  }

  // 学籍番号から計算できる初期パスワードへの変更（戻し）は認めない
  if (isInitialPassword(password, extractStudentNumberFromUser(user))) {
    return {
      success: false,
      error: "初期パスワードと同じパスワードは使用できません",
    };
  }

  const validation = validateInput(updateUserPasswordSchema, { password });
  if (!validation.success) {
    return {
      success: false,
      error: "パスワードは8文字以上で、大文字・小文字・数字を含む必要があります",
    };
  }

  // 本人による変更: 現在のセッションは維持され、他のセッションは Auth 側で破棄される
  const { error } = await supabase.auth.updateUser({
    password: validation.data.password,
  });

  if (error) {
    // 現在と同じパスワードは Auth (GoTrue) が same_password で拒否する
    if (error.code === "same_password") {
      return {
        success: false,
        error: "現在のパスワードと同じパスワードは使用できません",
      };
    }
    reportError(error, "updateUserPassword Auth update error");
    return { success: false, error: "パスワードの更新に失敗しました" };
  }

  // 一時パスワードの変更強制フラグを解除する。app_metadata は本人が書き換えられない
  // ため service role で更新する。
  if (passwordState.status === "must_change") {
    const admin = createAdminClient();
    // 変更の途中で管理者がパスワードを再発行していた場合、その新しいフラグを
    // 消さないよう、解除直前に期限が変更前と同じであることを確認する。
    // （管理 API に条件付き更新はないため、確認から解除までのごく短い間は残る）
    const { data: latest, error: latestError } =
      await admin.auth.admin.getUserById(user.id);
    if (latestError || !latest.user) {
      reportError(latestError, "updateUserPassword User re-read error");
      return { success: false, error: FLAG_CLEAR_FAILED_ERROR };
    }
    const latestState = evaluatePasswordChangeState(
      latest.user.app_metadata,
      new Date(),
    );
    if (
      latestState.status !== "ok" &&
      latestState.expiresAt === passwordState.expiresAt
    ) {
      const { error: clearError } = await admin.auth.admin.updateUserById(user.id, {
        app_metadata: CLEARED_PASSWORD_FLAGS,
      });
      if (clearError) {
        reportError(clearError, "updateUserPassword Flag clear error");
        return { success: false, error: FLAG_CLEAR_FAILED_ERROR };
      }
    }
  }

  // Refresh after every successful password update, including users whose
  // flags were already cleared. The token hook validates the updated metadata.
  const { error: refreshError } = await supabase.auth.refreshSession();
  if (refreshError) {
    reportError(refreshError, "updateUserPassword Session refresh error");
    const { error: signOutError } = await supabase.auth.signOut();
    if (signOutError) {
      reportError(signOutError, "updateUserPassword Sign-out after refresh failure");
    }
    revalidatePath("/settings");
    return { success: true, requiresLogin: true };
  }

  revalidatePath("/settings");
  return { success: true, requiresLogin: false };
}
