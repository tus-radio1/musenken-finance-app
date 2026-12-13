"use client";

import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { SELECTABLE_GROUP_TYPES } from "@/lib/roles/constants";

interface GroupTypeSelectProps {
  id: string;
  value: string;
  onChange: (value: string) => void;
}

/** Visibility select for a new accounting group; shows what the choice means. */
export function GroupTypeSelect({ id, value, onChange }: GroupTypeSelectProps) {
  const selected = SELECTABLE_GROUP_TYPES.find((t) => t.value === value);

  return (
    <div className="space-y-1">
      <Select value={value} onValueChange={onChange}>
        <SelectTrigger id={id} aria-describedby={`${id}-description`}>
          <SelectValue placeholder="公開範囲を選択" />
        </SelectTrigger>
        <SelectContent>
          {SELECTABLE_GROUP_TYPES.map((t) => (
            <SelectItem key={t.value} value={t.value}>
              {t.label}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
      <p id={`${id}-description`} className="text-xs text-muted-foreground">
        {selected?.description}
      </p>
    </div>
  );
}
