"use client";

/**
 * 変更履歴: 変更者の絞り込み欄
 * ページは GET フォームなので、選んだ ID を hidden input に載せて送る。
 * 「すべて」の値は従来の <select> と同じ空文字。
 */

import { useState } from "react";
import { Combobox, type ComboboxOption } from "@/components/ui/combobox";

type ActorFilterProps = {
  /** label の htmlFor と対応する id */
  id: string;
  /** クエリパラメータ名 */
  name: string;
  /** 「すべて」を先頭に、会計・部員の順で並べた候補 */
  options: ComboboxOption[];
  defaultValue: string;
};

export function ActorFilter({
  id,
  name,
  options,
  defaultValue,
}: ActorFilterProps) {
  const [value, setValue] = useState(defaultValue);

  return (
    <>
      <Combobox
        id={id}
        options={options}
        value={value}
        onValueChange={setValue}
        placeholder="すべて"
      />
      <input type="hidden" name={name} value={value} />
    </>
  );
}
