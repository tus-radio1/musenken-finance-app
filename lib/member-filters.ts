/**
 * 部員情報・部員管理で共通の絞り込みと並び替え。
 * 条件は URL のクエリで持ち、ここは URL の読み取りスキーマと純粋な判定だけを置く。
 */

import { z } from "zod";
import {
  nextSortState,
  parseListParam,
  type SortState,
} from "@/lib/filter-params";

export const MEMBER_GRADE_ALL = "all";

export const MEMBER_SORT_KEYS = ["name", "student_number", "grade"] as const;
export type MemberSortKey = (typeof MEMBER_SORT_KEYS)[number];

/** 学年は数字だけを受け付ける。それ以外は「すべて」に戻す */
const gradeParam = z
  .union([z.literal(MEMBER_GRADE_ALL), z.string().regex(/^\d{1,2}$/)])
  .catch(MEMBER_GRADE_ALL);

export const memberFilterParamsSchema = z.object({
  /** 氏名 */
  q: z.string().catch(""),
  /** 学籍番号 */
  number: z.string().catch(""),
  grade: gradeParam,
  /** 役職名のカンマ区切り */
  roles: z
    .string()
    .catch("")
    .transform((value) => parseListParam(value)),
  /** 現役部員のみ (`active=1`) */
  active: z
    .string()
    .catch("")
    .transform((value) => value === "1"),
  sort: z.enum(MEMBER_SORT_KEYS).optional().catch(undefined),
  dir: z.enum(["asc", "desc"]).catch("asc"),
});

export type MemberFilterParams = z.output<typeof memberFilterParamsSchema>;

export type FilterableMember = {
  name: string;
  student_number: string | null;
  grade: number | null;
};

export function hasActiveMemberFilter(filters: MemberFilterParams): boolean {
  return (
    filters.q !== "" ||
    filters.number !== "" ||
    filters.grade !== MEMBER_GRADE_ALL ||
    filters.roles.length > 0 ||
    filters.active
  );
}

export function filterMembers<T extends FilterableMember>(
  members: readonly T[],
  filters: MemberFilterParams,
  roleNamesOf: (member: T) => readonly string[],
): T[] {
  return members.filter((member) => {
    if (filters.q && !member.name.includes(filters.q)) return false;
    if (
      filters.number &&
      !(member.student_number ?? "").includes(filters.number)
    ) {
      return false;
    }
    if (
      filters.grade !== MEMBER_GRADE_ALL &&
      member.grade !== Number(filters.grade)
    ) {
      return false;
    }
    if (filters.roles.length > 0) {
      const memberRoles = roleNamesOf(member);
      if (!filters.roles.some((role) => memberRoles.includes(role))) {
        return false;
      }
    }
    if (filters.active && member.grade === 0) return false;
    return true;
  });
}

export function memberSortState(
  filters: MemberFilterParams,
): SortState<MemberSortKey> {
  return filters.sort ? { key: filters.sort, direction: filters.dir } : null;
}

export function sortMembers<T extends FilterableMember>(
  members: readonly T[],
  sort: SortState<MemberSortKey>,
): T[] {
  if (!sort) return [...members];
  const { key, direction } = sort;
  return [...members].sort((a, b) => {
    const cmp =
      key === "grade"
        ? (a.grade ?? 0) - (b.grade ?? 0)
        : (a[key] ?? "").localeCompare(b[key] ?? "", "ja");
    return direction === "asc" ? cmp : -cmp;
  });
}

/** 見出しクリックで次の並び替え状態を URL の値にする */
export function nextMemberSortPatch(
  filters: MemberFilterParams,
  key: MemberSortKey,
): { sort: MemberSortKey | undefined; dir: "asc" | "desc" } {
  const next = nextSortState(memberSortState(filters), key);
  return { sort: next?.key, dir: next?.direction ?? "asc" };
}

/** 「OB・OG」は学年 0 */
export function memberGradeLabel(grade: number): string {
  return grade === 0 ? "OB・OG" : `${grade}年`;
}
