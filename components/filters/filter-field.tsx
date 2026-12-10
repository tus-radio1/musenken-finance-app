import type { ReactNode } from "react";
import { Label } from "@/components/ui/label";
import { cn } from "@/lib/utils";

/** 絞り込み欄の標準幅。狭い画面では横いっぱいに広げる */
export const FILTER_FIELD_WIDTH_CLASS = "w-full sm:w-44";

type FilterFieldProps = {
  /** 入力欄の id。ラベルの htmlFor と対応させる */
  id: string;
  label: string;
  children: ReactNode;
  className?: string;
};

/** 見えるラベルつきの絞り込み欄。すべての絞り込み部品が共通で使う */
export function FilterField({
  id,
  label,
  children,
  className,
}: FilterFieldProps) {
  return (
    <div className={cn("space-y-1", FILTER_FIELD_WIDTH_CLASS, className)}>
      <Label htmlFor={id} className="text-xs text-muted-foreground">
        {label}
      </Label>
      {children}
    </div>
  );
}
