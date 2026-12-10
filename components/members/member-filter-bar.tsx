"use client";

import type { ReactNode } from "react";
import { FilterBar } from "@/components/filters/filter-bar";
import { CheckboxFilter } from "@/components/filters/checkbox-filter";
import { MultiSelectFilter } from "@/components/filters/multi-select-filter";
import { SearchFilter } from "@/components/filters/search-filter";
import {
  SelectFilter,
  type FilterOption,
} from "@/components/filters/select-filter";
import {
  memberGradeLabel,
  type MemberFilterParams,
} from "@/lib/member-filters";

type MemberFilterBarProps = {
  /** 画面ごとに ID が重ならないようにする接頭辞 */
  idPrefix: string;
  filters: MemberFilterParams;
  onChange: (patch: Partial<MemberFilterParams>) => void;
  onClear: () => void;
  hasActiveFilter: boolean;
  /** 一覧に現れる学年 (昇順) */
  grades: readonly number[];
  roleOptions: readonly string[];
  resultCount: { shown: number; total: number };
  /** 右端の操作 (部員の追加ボタンなど) */
  actions?: ReactNode;
};

/** 部員情報・部員管理で共通の絞り込み欄 */
export function MemberFilterBar({
  idPrefix,
  filters,
  onChange,
  onClear,
  hasActiveFilter,
  grades,
  roleOptions,
  resultCount,
  actions,
}: MemberFilterBarProps) {
  const gradeOptions: FilterOption[] = grades.map((grade) => ({
    value: String(grade),
    label: memberGradeLabel(grade),
  }));
  const roleFilterOptions: FilterOption[] = roleOptions.map((role) => ({
    value: role,
    label: role,
  }));

  return (
    // 追加ボタンなどは絞り込みグループの外に置き、右端 (バーの下端そろえ) に並べる
    <div className="flex flex-col gap-3 sm:flex-row sm:items-end">
      <FilterBar
        className="sm:flex-1"
        resultCount={resultCount}
        hasActiveFilter={hasActiveFilter}
        onClear={onClear}
      >
        <SearchFilter
          id={`${idPrefix}-name`}
          label="氏名"
          placeholder="名前で検索"
          value={filters.q}
          onValueChange={(q) => onChange({ q })}
        />
        <SearchFilter
          id={`${idPrefix}-student-number`}
          label="学籍番号"
          placeholder="学籍番号で検索"
          value={filters.number}
          onValueChange={(number) => onChange({ number })}
        />
        <SelectFilter
          id={`${idPrefix}-grade`}
          label="学年"
          value={filters.grade}
          onValueChange={(grade) => onChange({ grade })}
          options={gradeOptions}
          className="sm:w-32"
        />
        <MultiSelectFilter
          id={`${idPrefix}-roles`}
          label="役職"
          values={filters.roles}
          onValuesChange={(roles) => onChange({ roles })}
          options={roleFilterOptions}
          className="sm:w-36"
        />
        <CheckboxFilter
          id={`${idPrefix}-active-only`}
          label="現役部員のみ"
          checked={filters.active}
          onCheckedChange={(active) => onChange({ active })}
        />
      </FilterBar>
      {actions && <div className="sm:pb-4">{actions}</div>}
    </div>
  );
}
