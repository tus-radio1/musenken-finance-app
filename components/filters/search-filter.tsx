"use client";

import { useEffect, useRef, useState } from "react";
import { Search } from "lucide-react";
import { Input } from "@/components/ui/input";
import { FilterField } from "./filter-field";

/** URL へ反映するまでの待ち時間 (ミリ秒) */
export const SEARCH_DEBOUNCE_MS = 300;

type SearchFilterProps = {
  id: string;
  label: string;
  value: string;
  onValueChange: (value: string) => void;
  placeholder?: string;
  debounceMs?: number;
  className?: string;
};

/**
 * ラベルつきの検索欄。入力は手元の状態にすぐ反映し、URL への書き込みだけを
 * 間引く。「条件をクリア」や戻る操作で value が外から変わったら入力欄も追従する。
 */
export function SearchFilter({
  id,
  label,
  value,
  onValueChange,
  placeholder,
  debounceMs = SEARCH_DEBOUNCE_MS,
  className,
}: SearchFilterProps) {
  const [draft, setDraft] = useState(value);
  const lastEmitted = useRef(value);
  const timer = useRef<ReturnType<typeof setTimeout> | null>(null);
  // 間引き中のタイマーが古いコールバックを呼ばないよう、最新のものを参照する
  const latestOnValueChange = useRef(onValueChange);

  useEffect(() => {
    latestOnValueChange.current = onValueChange;
  }, [onValueChange]);

  useEffect(() => {
    if (value === lastEmitted.current) return;
    lastEmitted.current = value;
    if (timer.current) clearTimeout(timer.current);
    setDraft(value);
  }, [value]);

  useEffect(
    () => () => {
      if (timer.current) clearTimeout(timer.current);
    },
    [],
  );

  const emit = (next: string) => {
    lastEmitted.current = next;
    latestOnValueChange.current(next);
  };

  const handleChange = (next: string) => {
    setDraft(next);
    if (timer.current) clearTimeout(timer.current);
    if (debounceMs <= 0) {
      emit(next);
      return;
    }
    timer.current = setTimeout(() => emit(next), debounceMs);
  };

  return (
    <FilterField id={id} label={label} className={className}>
      <div className="relative">
        <Search
          className="absolute left-2.5 top-1/2 h-3.5 w-3.5 -translate-y-1/2 text-muted-foreground"
          aria-hidden="true"
        />
        <Input
          id={id}
          type="search"
          value={draft}
          placeholder={placeholder}
          onChange={(event) => handleChange(event.target.value)}
          className="pl-8"
        />
      </div>
    </FilterField>
  );
}
