/**
 * 支援金申請 (/subsidies) の絞り込み条件。URL のクエリが唯一の状態で、
 * サーバー (クエリ組み立て) とクライアント (入力欄) が同じスキーマで読む。
 */

import { z } from "zod";
import { Constants } from "@/lib/database.types";
import {
  LIST_ALL,
  allOrEnum,
  allOrUuidSchema,
  pageIndexSchema,
  searchTextSchema,
  sortDirectionSchema,
} from "@/lib/list-query";
import { nextSortState, type SortState } from "@/lib/filter-params";

export const SUBSIDY_ITEM_SORT_KEYS = ["created_at", "requested_amount"] as const;
export type SubsidyItemSortKey = (typeof SUBSIDY_ITEM_SORT_KEYS)[number];

/** 初回クリックの向き。金額は大きい順から (従来の動き)、申請日は昇順から */
const SORT_INITIAL_DIRECTION: Record<SubsidyItemSortKey, "asc" | "desc"> = {
  created_at: "asc",
  requested_amount: "desc",
};

export const subsidyItemFilterSchema = z.object({
  /** 項目名 (部分一致) */
  q: searchTextSchema,
  /** 支援金の種別 */
  category: allOrEnum(Constants.public.Enums.subsidy_category),
  /** 収支 */
  income: allOrEnum(Constants.public.Enums.income_type),
  /** 会計グループ */
  group: allOrUuidSchema,
  /** 申請の状態 */
  status: allOrEnum(Constants.public.Enums.subsidy_status),
  sort: z.enum(SUBSIDY_ITEM_SORT_KEYS).optional().catch(undefined),
  dir: sortDirectionSchema,
  page: pageIndexSchema,
});

export type SubsidyItemFilters = z.output<typeof subsidyItemFilterSchema>;

/** 絞り込み欄に対応する URL のキー (並び替えとページは含まない) */
export const SUBSIDY_ITEM_FILTER_KEYS = [
  "q",
  "category",
  "income",
  "group",
  "status",
] as const;

export function hasActiveSubsidyItemFilter(filters: SubsidyItemFilters): boolean {
  return (
    filters.q.trim() !== "" ||
    filters.category !== LIST_ALL ||
    filters.income !== LIST_ALL ||
    filters.group !== LIST_ALL ||
    filters.status !== LIST_ALL
  );
}

export function subsidyItemSortState(
  filters: SubsidyItemFilters,
): SortState<SubsidyItemSortKey> {
  return filters.sort ? { key: filters.sort, direction: filters.dir } : null;
}

/** 見出しクリックで次の並び替え状態を URL の値にする */
export function nextSubsidyItemSortPatch(
  filters: SubsidyItemFilters,
  key: SubsidyItemSortKey,
): { sort: SubsidyItemSortKey | undefined; dir: "asc" | "desc" } {
  const next = nextSortState(
    subsidyItemSortState(filters),
    key,
    SORT_INITIAL_DIRECTION[key],
  );
  return { sort: next?.key, dir: next?.direction ?? "asc" };
}
