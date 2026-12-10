import { Input } from "@/components/ui/input";
import { FilterField } from "./filter-field";

type DateFilterProps = {
  id: string;
  name: string;
  label: string;
  defaultValue?: string;
  className?: string;
};

/** GET フォーム用の日付欄。期間は開始日・終了日の 2 つを並べて使う */
export function DateFilter({
  id,
  name,
  label,
  defaultValue,
  className,
}: DateFilterProps) {
  return (
    <FilterField id={id} label={label} className={className}>
      <Input id={id} name={name} type="date" defaultValue={defaultValue} />
    </FilterField>
  );
}
