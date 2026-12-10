"use client";

import { useMemo } from "react";
import { useFilterParams } from "@/components/filters/use-filter-params";
import {
  filterMembers,
  hasActiveMemberFilter,
  memberFilterParamsSchema,
  memberSortState,
  nextMemberSortPatch,
  sortMembers,
  type FilterableMember,
  type MemberFilterParams,
  type MemberSortKey,
} from "@/lib/member-filters";

const MEMBER_FILTER_KEYS = [
  "q",
  "number",
  "grade",
  "roles",
  "active",
] as const;

export type MemberListState<T> = {
  filters: MemberFilterParams;
  /** 絞り込みと並び替えを済ませた行 */
  rows: T[];
  hasActiveFilter: boolean;
  sort: ReturnType<typeof memberSortState>;
  setFilters: (patch: Partial<MemberFilterParams>) => void;
  clearFilters: () => void;
  toggleSort: (key: MemberSortKey) => void;
};

/**
 * 部員情報・部員管理で共通の「URL の条件 → 絞り込み → 並び替え」。
 * roleNamesOf は再描画のたびに作り直さないよう、モジュール直下の関数を渡す。
 */
export function useMemberList<T extends FilterableMember>(
  members: readonly T[],
  roleNamesOf: (member: T) => readonly string[],
): MemberListState<T> {
  const { values: filters, setParams, clearParams } = useFilterParams(
    memberFilterParamsSchema,
  );

  const rows = useMemo(
    () =>
      sortMembers(
        filterMembers(members, filters, roleNamesOf),
        memberSortState(filters),
      ),
    [members, filters, roleNamesOf],
  );

  return {
    filters,
    rows,
    hasActiveFilter: hasActiveMemberFilter(filters),
    sort: memberSortState(filters),
    setFilters: setParams,
    clearFilters: () => clearParams(MEMBER_FILTER_KEYS),
    toggleSort: (key) => setParams(nextMemberSortPatch(filters, key)),
  };
}
