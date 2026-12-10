/**
 * 経費申請 (/applications) の絞り込み条件。URL のクエリが唯一の状態で、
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

export const APPLICATION_SORT_KEYS = ["date", "amount"] as const;
export type ApplicationSortKey = (typeof APPLICATION_SORT_KEYS)[number];

/** 初回クリックの向き。金額は大きい順から (従来の動き)、日付は昇順から */
const SORT_INITIAL_DIRECTION: Record<ApplicationSortKey, "asc" | "desc"> = {
  date: "asc",
  amount: "desc",
};

export const APPLICATION_INCOME_VALUES = ["expense", "income"] as const;

export const applicationFilterSchema = z.object({
  /** 概要 (部分一致) */
  q: searchTextSchema,
  /** 承認状態 */
  status: allOrEnum(Constants.public.Enums.approval_status),
  /** 収支 (金額の符号。支出は負、収入は 0 以上) */
  income: allOrEnum(APPLICATION_INCOME_VALUES),
  /** 会計グループ */
  group: allOrUuidSchema,
  sort: z.enum(APPLICATION_SORT_KEYS).optional().catch(undefined),
  dir: sortDirectionSchema,
  page: pageIndexSchema,
});

export type ApplicationFilters = z.output<typeof applicationFilterSchema>;

/** 絞り込み欄に対応する URL のキー (並び替えとページは含まない) */
export const APPLICATION_FILTER_KEYS = ["q", "status", "income", "group"] as const;

export function hasActiveApplicationFilter(filters: ApplicationFilters): boolean {
  return (
    filters.q.trim() !== "" ||
    filters.status !== LIST_ALL ||
    filters.income !== LIST_ALL ||
    filters.group !== LIST_ALL
  );
}

/** 見える会計グループにない ID は「すべて」に戻す (他人のグループ ID を URL に入れても無視する) */
export function resolveVisibleGroup(
  filters: ApplicationFilters,
  visibleGroupIds: readonly string[],
): ApplicationFilters {
  if (filters.group === LIST_ALL || visibleGroupIds.includes(filters.group)) {
    return filters;
  }
  return { ...filters, group: LIST_ALL };
}

export function applicationSortState(
  filters: ApplicationFilters,
): SortState<ApplicationSortKey> {
  return filters.sort ? { key: filters.sort, direction: filters.dir } : null;
}

/** 見出しクリックで次の並び替え状態を URL の値にする */
export function nextApplicationSortPatch(
  filters: ApplicationFilters,
  key: ApplicationSortKey,
): { sort: ApplicationSortKey | undefined; dir: "asc" | "desc" } {
  const next = nextSortState(
    applicationSortState(filters),
    key,
    SORT_INITIAL_DIRECTION[key],
  );
  return { sort: next?.key, dir: next?.direction ?? "asc" };
}
