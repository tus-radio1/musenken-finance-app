"use client";

/**
 * 支援金申請一覧: フィルタ・検索バー
 * 項目名の検索と、種別・収支・会計区分・状態の絞り込み。条件は URL に持ち、
 * サーバーが全件から絞る。
 */

import { useMemo } from "react";
import { FilterBar } from "@/components/filters/filter-bar";
import { SearchFilter } from "@/components/filters/search-filter";
import { SelectFilter } from "@/components/filters/select-filter";
import type { FilterParamPatch } from "@/lib/filter-params";
import type { SubsidyItemFilters } from "@/lib/subsidy-item-filters";
import { CATEGORY_LABELS } from "@/lib/constants/subsidy";
import { getStatusOptions } from "@/lib/status-display";

const CATEGORY_OPTIONS = [
  { value: "activity", label: CATEGORY_LABELS.activity },
  { value: "league", label: CATEGORY_LABELS.league },
  { value: "special", label: CATEGORY_LABELS.special },
];

const INCOME_OPTIONS = [
  { value: "expense", label: "支出" },
  { value: "income", label: "収入" },
];

type ItemsFilterBarProps = {
  filters: SubsidyItemFilters;
  onChange: (patch: FilterParamPatch) => void;
  onClear: () => void;
  hasActiveFilter: boolean;
  accountingGroups: { id: string; name: string }[];
  /** 表示中の行数と、条件に合う総数 */
  resultCount: { shown: number; total: number };
};

export function ItemsFilterBar({
  filters,
  onChange,
  onClear,
  hasActiveFilter,
  accountingGroups,
  resultCount,
}: ItemsFilterBarProps) {
  const groupOptions = useMemo(
    () => accountingGroups.map((g) => ({ value: g.id, label: g.name })),
    [accountingGroups],
  );
  const statusOptions = useMemo(
    () =>
      getStatusOptions("subsidy").map(({ value, label }) => ({ value, label })),
    [],
  );

  return (
    <FilterBar
      resultCount={resultCount}
      hasActiveFilter={hasActiveFilter}
      onClear={onClear}
    >
      <SearchFilter
        id="subsidies-filter-q"
        label="項目名"
        placeholder="項目名で検索"
        value={filters.q}
        onValueChange={(q) => onChange({ q })}
        className="sm:w-64"
      />
      <SelectFilter
        id="subsidies-filter-category"
        label="種別"
        value={filters.category}
        onValueChange={(category) => onChange({ category })}
        options={CATEGORY_OPTIONS}
      />
      <SelectFilter
        id="subsidies-filter-income"
        label="収支"
        value={filters.income}
        onValueChange={(income) => onChange({ income })}
        options={INCOME_OPTIONS}
        className="sm:w-32"
      />
      <SelectFilter
        id="subsidies-filter-group"
        label="会計区分"
        value={filters.group}
        onValueChange={(group) => onChange({ group })}
        options={groupOptions}
      />
      <SelectFilter
        id="subsidies-filter-status"
        label="状態"
        value={filters.status}
        onValueChange={(status) => onChange({ status })}
        options={statusOptions}
        className="sm:w-40"
      />
    </FilterBar>
  );
}
