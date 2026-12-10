"use client";

import { ChevronDown } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover";
import { FilterField } from "./filter-field";
import type { FilterOption } from "./select-filter";

type MultiSelectFilterProps = {
  id: string;
  label: string;
  values: readonly string[];
  onValuesChange: (values: string[]) => void;
  options: readonly FilterOption[];
  allLabel?: string;
  className?: string;
};

/** チェックボックスで複数選ぶ絞り込み。何も選ばないと「すべて」 */
export function MultiSelectFilter({
  id,
  label,
  values,
  onValuesChange,
  options,
  allLabel = "すべて",
  className,
}: MultiSelectFilterProps) {
  const toggle = (value: string) => {
    onValuesChange(
      values.includes(value)
        ? values.filter((item) => item !== value)
        : [...values, value],
    );
  };

  return (
    <FilterField id={id} label={label} className={className}>
      <Popover>
        <PopoverTrigger asChild>
          <Button
            id={id}
            type="button"
            variant="outline"
            className="w-full justify-between font-normal"
          >
            <span className="truncate">
              {values.length === 0 ? allLabel : `${values.length}件選択中`}
            </span>
            <ChevronDown
              className="ml-1 h-3.5 w-3.5 shrink-0 text-muted-foreground"
              aria-hidden="true"
            />
          </Button>
        </PopoverTrigger>
        <PopoverContent className="w-48 p-2" align="start">
          <div className="space-y-1">
            {options.map((option) => (
              <label
                key={option.value}
                className="flex cursor-pointer items-center gap-2 rounded px-2 py-1.5 text-sm hover:bg-muted"
              >
                <Checkbox
                  checked={values.includes(option.value)}
                  onCheckedChange={() => toggle(option.value)}
                />
                {option.label}
              </label>
            ))}
          </div>
        </PopoverContent>
      </Popover>
    </FilterField>
  );
}
