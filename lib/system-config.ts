import "server-only";

import { unstable_cache } from "next/cache";
import { ACCOUNTING_USER_ID_FALLBACK } from "@/lib/system-config.shared";
import { createAdminClient } from "@/utils/supabase/server";
import { reportError } from "@/lib/report-error";

export { ACCOUNTING_USER_ID_FALLBACK } from "@/lib/system-config.shared";

/**
 * Env/fallback accounting user ID. Only the last resort inside
 * getAccountingUserId; every screen must use that DB-backed getter instead.
 */
function getAccountingUserIdSync(): string {
  return process.env.ACCOUNTING_SYSTEM_USER_ID ?? ACCOUNTING_USER_ID_FALLBACK;
}

/**
 * Get accounting system user ID from DB system_config table.
 * Cached with unstable_cache (revalidate: 3600s).
 * Falls back to env var, then hardcoded value.
 */
export const getAccountingUserId = unstable_cache(
  async (): Promise<string> => {
    try {
      const supabase = createAdminClient();
      const { data } = await supabase
        .from("system_config")
        .select("value")
        .eq("key", "accounting_user_id")
        .single();
      return data?.value ?? getAccountingUserIdSync();
    } catch {
      return getAccountingUserIdSync();
    }
  },
  ["system_config_accounting_user_id"],
  { revalidate: 3600, tags: ["system_config"] },
);

/** Server-only flag read; fail closed and never accept a browser override. */
export async function isSubsidyPurchaseEnabled(): Promise<boolean> {
  try {
    const { data, error } = await createAdminClient().from("system_config")
      .select("value").eq("key", "subsidy_linked_ledger_enabled").single();
    if (error) { reportError(error, "subsidy flag Read failed"); return false; }
    return data?.value === "true";
  } catch (error) {
    reportError(error, "subsidy flag Read failed");
    return false;
  }
}
