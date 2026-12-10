"use client";

import { ArrowDown, ArrowUp, ArrowUpDown } from "lucide-react";
import { Button } from "@/components/ui/button";
import type { SortState } from "@/lib/filter-params";

type SortableHeaderProps<K extends string> = {
  label: string;
  sortKey: K;
  current: SortState<K>;
  onToggle: (key: K) => void;
};

/** 表の見出しに置く並び替えボタン。昇順 → 降順 → 解除 の順に進む */
export function SortableHeader<K extends string>({
  label,
  sortKey,
  current,
  onToggle,
}: SortableHeaderProps<K>) {
  const isActive = current?.key === sortKey;
  const Icon = isActive
    ? current.direction === "asc"
      ? ArrowUp
      : ArrowDown
    : ArrowUpDown;

  return (
    <Button
      type="button"
      variant="ghost"
      size="sm"
      className="-ml-3 h-8 gap-1 text-xs font-medium"
      onClick={() => onToggle(sortKey)}
    >
      {label}
      <Icon
        className={`h-3.5 w-3.5 ${
          isActive ? "text-foreground" : "text-muted-foreground/50"
        }`}
        aria-hidden="true"
      />
    </Button>
  );
}
