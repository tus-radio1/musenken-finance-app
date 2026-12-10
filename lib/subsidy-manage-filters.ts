/**
 * 支援金管理の絞り込みと並び替え。
 * 条件は URL のクエリで持つ。ここには URL の読み取りスキーマと純粋な判定だけを置く
 * (一覧は年度ぶんをまとめて読み込み、画面内で絞る)。
 */

import { z } from "zod";
import type { SortDirection } from "@/lib/filter-params";
import { getStatusOptions } from "@/lib/status-display";

/** 「すべて」を表す値。既定値が空でない項目は、これを既定値にして URL から外す */
export const MANAGE_FILTER_ALL = "all";

export const MANAGE_CATEGORY_OPTIONS = [
  { value: "activity", label: "活動" },
  { value: "league", label: "連盟" },
  { value: "special", label: "特別" },
] as const;
export const MANAGE_TERM_OPTIONS = [
  { value: "1", label: "第1期" },
  { value: "2", label: "第2期" },
  { value: "3", label: "第3期" },
] as const;

export const MANAGE_SORT_KEYS = ["created_at", "requested_amount"] as const;
export type ManageSortKey = (typeof MANAGE_SORT_KEYS)[number];

export const MANAGE_SORT_LABELS: Record<ManageSortKey, string> = {
  created_at: "申請日",
  requested_amount: "申請額",
};

const oneOfOrAll = (allowed: readonly string[]) =>
  z
    .string()
    .refine((value) => allowed.includes(value))
    .catch(MANAGE_FILTER_ALL);

export const manageFilterParamsSchema = z.object({
  /** 項目名 */
  q: z.string().catch(""),
  category: oneOfOrAll(MANAGE_CATEGORY_OPTIONS.map((option) => option.value)),
  term: oneOfOrAll(MANAGE_TERM_OPTIONS.map((option) => option.value)),
  /** 申請者の id。空は「すべて」 */
  applicant: z.string().catch(""),
  status: oneOfOrAll(getStatusOptions("subsidy").map(({ value }) => value)),
  /** 既定は申請日の新しい順 */
  sort: z.enum(MANAGE_SORT_KEYS).catch("created_at"),
  dir: z.enum(["asc", "desc"]).catch("desc"),
});

export type ManageFilterParams = z.output<typeof manageFilterParamsSchema>;

/** 「条件をクリア」で戻すキー。並び順は条件ではないので残す */
export const MANAGE_FILTER_KEYS = [
  "q",
  "category",
  "term",
  "applicant",
  "status",
] as const;

export type FilterableSubsidy = {
  category: string;
  term: number;
  name: string;
  applicant_id: string;
  status: string;
  created_at: string;
  requested_amount: number;
};

/** 候補にない申請者の id は「すべて」に戻す (共有された URL が古くても空にならない) */
export function effectiveManageFilters(
  filters: ManageFilterParams,
  applicantIds: readonly string[],
): ManageFilterParams {
  return applicantIds.includes(filters.applicant)
    ? filters
    : { ...filters, applicant: "" };
}

export function hasActiveManageFilter(filters: ManageFilterParams): boolean {
  return (
    filters.q.trim() !== "" ||
    filters.category !== MANAGE_FILTER_ALL ||
    filters.term !== MANAGE_FILTER_ALL ||
    filters.applicant !== "" ||
    filters.status !== MANAGE_FILTER_ALL
  );
}

export function filterAndSortSubsidies<T extends FilterableSubsidy>(
  items: readonly T[],
  filters: ManageFilterParams,
): T[] {
  const query = filters.q.toLowerCase().trim();
  const filtered = items.filter((item) => {
    if (filters.category !== MANAGE_FILTER_ALL && item.category !== filters.category) return false;
    if (filters.term !== MANAGE_FILTER_ALL && String(item.term) !== filters.term) return false;
    if (query && !item.name.toLowerCase().includes(query)) return false;
    if (filters.applicant !== "" && item.applicant_id !== filters.applicant) return false;
    if (filters.status !== MANAGE_FILTER_ALL && item.status !== filters.status) return false;
    return true;
  });
  const sign = filters.dir === "asc" ? 1 : -1;
  return filtered.sort((a, b) => {
    const diff =
      filters.sort === "created_at"
        ? new Date(a.created_at).getTime() - new Date(b.created_at).getTime()
        : a.requested_amount - b.requested_amount;
    return diff * sign;
  });
}

/** 見出し・並び替え欄の操作。同じ列は向きを反転し、別の列は新しい順 (降順) から始める */
export function nextManageSortPatch(
  filters: ManageFilterParams,
  key: ManageSortKey,
): { sort: ManageSortKey; dir: SortDirection } {
  if (filters.sort === key) {
    return { sort: key, dir: filters.dir === "desc" ? "asc" : "desc" };
  }
  return { sort: key, dir: "desc" };
}

/** モバイルの「並び替え」欄の選択肢。値は `<キー>:<向き>` */
export const MANAGE_SORT_CHOICES = MANAGE_SORT_KEYS.flatMap((key) =>
  (["desc", "asc"] as const).map((dir) => ({
    value: `${key}:${dir}`,
    label: `${MANAGE_SORT_LABELS[key]} (${
      key === "created_at"
        ? dir === "desc" ? "新しい順" : "古い順"
        : dir === "desc" ? "多い順" : "少ない順"
    })`,
  })),
);

/** 並び替え欄の値を URL の sort / dir に直す。不正な値は null */
export function parseManageSortChoice(
  value: string,
): { sort: ManageSortKey; dir: SortDirection } | null {
  const [sort, dir] = value.split(":");
  const parsed = z
    .object({ sort: z.enum(MANAGE_SORT_KEYS), dir: z.enum(["asc", "desc"]) })
    .safeParse({ sort, dir });
  return parsed.success ? parsed.data : null;
}
