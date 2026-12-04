/**
 * Caller-scoped lookups that must remain subject to row-level security.
 * These reads intentionally do not use a globally shared cache: their result
 * depends on the authenticated user's visibility.
 */

import "server-only";

import type { SupabaseServerClient } from "@/lib/auth/types";

export async function getAccountingGroups(supabase: SupabaseServerClient) {
  const { data, error } = await supabase
    .from("accounting_groups")
    .select("id, name, is_active, type")
    .order("name");
  if (error) throw new Error("Failed to fetch accounting groups");
  return data ?? [];
}

export async function getFiscalYears(supabase: SupabaseServerClient) {
  const { data, error } = await supabase
    .from("fiscal_years")
    .select("year, is_current")
    .order("year", { ascending: false });
  if (error) throw new Error("Failed to fetch fiscal years");
  return data ?? [];
}
