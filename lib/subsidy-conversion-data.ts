import type { AuthContext } from "@/lib/auth/types";
import { inventorySchema } from "@/lib/subsidy-conversion";

export async function readSubsidyConversionInventory(auth: AuthContext) {
  const { data, error } = await auth.supabase.rpc("get_subsidy_conversion_inventory");
  return error ? null : inventorySchema.safeParse(data).data ?? null;
}
