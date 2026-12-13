import "server-only";

import type { SupabaseServerClient } from "@/lib/auth/types";
import type { ApplicationFilters } from "@/lib/application-filters";
import {
  LIST_ALL,
  buildContainsPattern,
  isAscending,
  pageRange,
} from "@/lib/list-query";

/**
 * 自分の経費申請の 1 ページ分。絞り込みと並び替えは全件に対して DB で行う。
 *
 * 並びは日付 (または金額) の次に必ず `created_at desc`、`id desc` を置く。
 * 同じ日付の行がページをまたいでも順序が安定するようにするため。
 */
export async function readApplications(
  supabase: SupabaseServerClient,
  userId: string,
  filters: ApplicationFilters,
) {
  let query = supabase
    .from("transactions")
    .select(
      "id, version, approved_by, approved_at, date, amount, description, transaction_kind, approval_status, rejected_reason, accounting_group_id, accounting_groups(name, type), financial_account_id, financial_accounts(name, is_active), receipt_url, remarks, created_by, subsidy_item_id, fiscal_years(is_current)",
      { count: "exact" },
    )
    .eq("created_by", userId)
    .is("deleted_at", null);

  const pattern = buildContainsPattern(filters.q);
  if (pattern) query = query.ilike("description", pattern);
  if (filters.status !== LIST_ALL) {
    query = query.eq("approval_status", filters.status);
  }
  if (filters.income === "expense") query = query.lt("amount", 0);
  if (filters.income === "income") query = query.gte("amount", 0);
  if (filters.group !== LIST_ALL) {
    query = query.eq("accounting_group_id", filters.group);
  }

  const ascending = isAscending(filters.dir);
  query =
    filters.sort === "amount"
      ? query
          // 金額の絶対値 (支出は負で保存される)。DB の計算フィールド public.amount_abs
          .order("amount_abs", { ascending })
          .order("date", { ascending: false })
      : query.order("date", { ascending: filters.sort ? ascending : false });

  const { from, to } = pageRange(filters.page);
  return query
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .range(from, to);
}
