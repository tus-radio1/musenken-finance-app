"use server";

import { resolveAuthWithRoles } from "@/lib/auth/context";
import { verifyAdmin } from "@/lib/auth/permissions";

const MONITORING_CHECK_SERVER_MESSAGE = "Sentry monitoring check (server action)";

/**
 * Sentry へ届くかを確かめるため、固定メッセージのエラーをわざと投げる。
 * ページ側の表示制限だけに頼らず、Server Action を直接呼ばれても
 * 管理者以外には投げない（拒否メッセージを返すだけ）。
 */
export async function throwMonitoringCheckError(): Promise<{ error: string }> {
  const authResult = await resolveAuthWithRoles();
  if (!authResult.ok) return { error: authResult.error };

  const permission = await verifyAdmin(authResult.context, authResult.access);
  if (!permission.ok) return { error: permission.error };

  throw new Error(MONITORING_CHECK_SERVER_MESSAGE);
}
