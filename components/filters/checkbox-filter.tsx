"use client";

import { Checkbox } from "@/components/ui/checkbox";

type CheckboxFilterProps = {
  id: string;
  label: string;
  checked: boolean;
  onCheckedChange: (checked: boolean) => void;
};

/** 「現役部員のみ」のような ON/OFF の絞り込み。ほかの欄と下端をそろえる */
export function CheckboxFilter({
  id,
  label,
  checked,
  onCheckedChange,
}: CheckboxFilterProps) {
  return (
    <div className="flex h-9 items-center gap-2">
      <Checkbox
        id={id}
        checked={checked}
        onCheckedChange={(value) => onCheckedChange(value === true)}
      />
      <label
        htmlFor={id}
        className="cursor-pointer text-sm text-muted-foreground"
      >
        {label}
      </label>
    </div>
  );
}
