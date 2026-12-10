import "server-only";

import type { SupabaseServerClient } from "@/lib/auth/types";
import type { SubsidyItemFilters } from "@/lib/subsidy-item-filters";
import {
  LIST_ALL,
  buildContainsPattern,
  isAscending,
  pageRange,
} from "@/lib/list-query";

/**
 * 自分の支援金申請の 1 ページ分。絞り込みと並び替えは全件に対して DB で行う。
 *
 * 既定は申請日の新しい順。どの並びでも最後に `created_at desc`、`id desc` を
 * 置き、同じ値の行がページをまたいでも順序が安定するようにする。
 */
export async function readMySubsidyItems(
  supabase: SupabaseServerClient,
  applicantId: string,
  filters: SubsidyItemFilters,
) {
  let query = supabase
    .from("subsidy_items")
    .select(
      "id, category, term, expense_type, income_type, name, requested_amount, approved_amount, status, ledger_mode, version, filing_locked, justification, usage_period, evidence_url, receipt_url, remarks, date, created_at, accounting_group_id, accounting_groups(name)",
      { count: "exact" },
    )
    .eq("applicant_id", applicantId)
    .is("deleted_at", null);

  const pattern = buildContainsPattern(filters.q);
  if (pattern) query = query.ilike("name", pattern);
  if (filters.category !== LIST_ALL) query = query.eq("category", filters.category);
  if (filters.income !== LIST_ALL) query = query.eq("income_type", filters.income);
  if (filters.group !== LIST_ALL) {
    query = query.eq("accounting_group_id", filters.group);
  }
  if (filters.status !== LIST_ALL) query = query.eq("status", filters.status);

  const ascending = isAscending(filters.dir);
  if (filters.sort === "requested_amount") {
    query = query.order("requested_amount", { ascending });
  } else if (filters.sort === "created_at") {
    query = query.order("created_at", { ascending });
  }

  const { from, to } = pageRange(filters.page);
  return query
    .order("created_at", { ascending: false })
    .order("id", { ascending: false })
    .range(from, to);
}

export type SubsidySummaryRow = {
  category: string;
  status: string;
  requested_amount: number;
};

export type SubsidySummary = {
  /** 受付中 (pending) の件数 */
  pendingCount: number;
  totalRequested: number;
  categoryCounts: { activity: number; league: number; special: number };
  /** 全申請数 */
  totalCount: number;
};

/**
 * 集計カード用に、自分の支援金申請をすべて読む。絞り込み・並び替え・ページには
 * 左右されない (カードの数字は一覧の条件で変わらない)。範囲は一覧と同じ
 * (本人の申請、論理削除を除く)。
 */
export async function readMySubsidySummaryRows(
  supabase: SupabaseServerClient,
  applicantId: string,
) {
  return supabase
    .from("subsidy_items")
    .select("category, status, requested_amount")
    .eq("applicant_id", applicantId)
    .is("deleted_at", null);
}

export function summarizeSubsidyItems(
  rows: readonly SubsidySummaryRow[],
): SubsidySummary {
  const countOf = (category: string) =>
    rows.filter((row) => row.category === category).length;
  return {
    pendingCount: rows.filter((row) => row.status === "pending").length,
    totalRequested: rows.reduce((sum, row) => sum + row.requested_amount, 0),
    categoryCounts: {
      activity: countOf("activity"),
      league: countOf("league"),
      special: countOf("special"),
    },
    totalCount: rows.length,
  };
}
