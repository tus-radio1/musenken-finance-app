"use client";

import { useState } from "react";
import { Combobox, type ComboboxOption } from "@/components/ui/combobox";
import { FilterField } from "./filter-field";

/** 「すべて」を表す値。URL・フォームでは値なし (空文字) として扱う */
export const COMBOBOX_ALL_VALUE = "";

type ComboboxFilterProps = {
  id: string;
  label: string;
  /** 「すべて」を除いた候補。部員なら buildMemberOptions の結果 */
  options: readonly ComboboxOption[];
  allLabel?: string;
  /** 渡すと制御コンポーネントになる */
  value?: string;
  onValueChange?: (value: string) => void;
  /** GET フォームで送るときの名前と初期値 (hidden input で送る) */
  name?: string;
  defaultValue?: string;
  searchPlaceholder?: string;
  className?: string;
};

/**
 * 検索つきプルダウンの絞り込み (Issue #70 の Combobox を使う)。
 * URL で持つ画面は value / onValueChange、GET フォームの画面は name /
 * defaultValue で使う。
 */
export function ComboboxFilter({
  id,
  label,
  options,
  allLabel = "すべて",
  value,
  onValueChange,
  name,
  defaultValue = COMBOBOX_ALL_VALUE,
  searchPlaceholder,
  className,
}: ComboboxFilterProps) {
  const [inner, setInner] = useState(defaultValue);
  const current = value ?? inner;

  const handleChange = (next: string) => {
    if (value === undefined) setInner(next);
    onValueChange?.(next);
  };

  return (
    <FilterField id={id} label={label} className={className}>
      <Combobox
        id={id}
        options={[{ value: COMBOBOX_ALL_VALUE, label: allLabel }, ...options]}
        value={current}
        onValueChange={handleChange}
        placeholder={allLabel}
        searchPlaceholder={searchPlaceholder}
      />
      {name && <input type="hidden" name={name} value={current} />}
    </FilterField>
  );
}
