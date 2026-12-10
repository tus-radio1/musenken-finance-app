"use client";

import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { FilterField } from "./filter-field";

/** 「すべて」を表す値。Radix の Select は空文字を値にできないため */
export const FILTER_ALL_VALUE = "all";

export type FilterOption = { value: string; label: string };

type SelectFilterProps = {
  id: string;
  label: string;
  value: string;
  onValueChange: (value: string) => void;
  options: readonly FilterOption[];
  allLabel?: string;
  className?: string;
};

/** 「すべて」を先頭に置いた単一選択の絞り込み */
export function SelectFilter({
  id,
  label,
  value,
  onValueChange,
  options,
  allLabel = "すべて",
  className,
}: SelectFilterProps) {
  return (
    <FilterField id={id} label={label} className={className}>
      <Select value={value} onValueChange={onValueChange}>
        <SelectTrigger id={id} className="w-full">
          <SelectValue placeholder={allLabel} />
        </SelectTrigger>
        <SelectContent>
          <SelectItem value={FILTER_ALL_VALUE}>{allLabel}</SelectItem>
          {options.map((option) => (
            <SelectItem key={option.value} value={option.value}>
              {option.label}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
    </FilterField>
  );
}
