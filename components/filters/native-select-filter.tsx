import { FilterField } from "./filter-field";
import type { FilterOption } from "./select-filter";

const NATIVE_SELECT_CLASS =
  "h-9 w-full rounded-md border border-input bg-background px-3 text-sm";

type NativeSelectFilterProps = {
  id: string;
  name: string;
  label: string;
  defaultValue?: string;
  options: readonly FilterOption[];
  allLabel?: string;
  className?: string;
};

/**
 * GET フォーム用の単一選択。ブラウザ標準の select なので JavaScript なしでも
 * 送信できる。「すべて」の値は空文字。
 */
export function NativeSelectFilter({
  id,
  name,
  label,
  defaultValue = "",
  options,
  allLabel = "すべて",
  className,
}: NativeSelectFilterProps) {
  return (
    <FilterField id={id} label={label} className={className}>
      <select
        id={id}
        name={name}
        defaultValue={defaultValue}
        className={NATIVE_SELECT_CLASS}
      >
        <option value="">{allLabel}</option>
        {options.map((option) => (
          <option key={option.value} value={option.value}>
            {option.label}
          </option>
        ))}
      </select>
    </FilterField>
  );
}
