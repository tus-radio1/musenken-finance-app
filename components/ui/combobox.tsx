"use client"

import * as React from "react"
import { CheckIcon, ChevronsUpDownIcon } from "lucide-react"

import { cn } from "@/lib/utils"
import { Button } from "@/components/ui/button"
import {
  Command,
  CommandEmpty,
  CommandGroup,
  CommandInput,
  CommandItem,
  CommandList,
} from "@/components/ui/command"
import {
  Popover,
  PopoverContent,
  PopoverTrigger,
} from "@/components/ui/popover"

export type ComboboxOption = { value: string; label: string }

const DEFAULT_PLACEHOLDER = "選択してください"
const DEFAULT_SEARCH_PLACEHOLDER = "名前で検索"
const DEFAULT_EMPTY_TEXT = "該当する部員がいません"

const LIST_LABEL = "候補"

/** 全角英数・半角カナなどの表記ゆれをそろえ、大文字小文字を区別しない形にする */
function normalizeForSearch(text: string): string {
  return text.trim().normalize("NFKC").toLowerCase()
}

/**
 * ラベルの大文字小文字・全角半角を区別しない部分一致で候補を絞り込む。
 * あいまい検索のスコアで並べ替えず、元の並び順(会計の先頭固定を含む)を保つ。
 */
export function filterComboboxOptions(
  options: readonly ComboboxOption[],
  query: string,
): ComboboxOption[] {
  const needle = normalizeForSearch(query)
  if (needle === "") return [...options]
  return options.filter((option) =>
    normalizeForSearch(option.label).includes(needle)
  )
}

type ComboboxProps = Omit<
  React.ComponentProps<typeof Button>,
  "value" | "onChange" | "children"
> & {
  options: readonly ComboboxOption[]
  value: string | undefined
  onValueChange: (value: string) => void
  placeholder?: string
  searchPlaceholder?: string
  emptyText?: string
}

/**
 * 検索つきプルダウン。トリガーは role="combobox" のボタンで、
 * shadcn の FormControl が渡す id / aria-* をそのままトリガーに引き継ぐ。
 */
function Combobox({
  options,
  value,
  onValueChange,
  placeholder = DEFAULT_PLACEHOLDER,
  searchPlaceholder = DEFAULT_SEARCH_PLACEHOLDER,
  emptyText = DEFAULT_EMPTY_TEXT,
  className,
  disabled,
  ...triggerProps
}: ComboboxProps) {
  const [open, setOpen] = React.useState(false)
  const [query, setQuery] = React.useState("")

  const selected = options.find((option) => option.value === value)
  const visibleOptions = filterComboboxOptions(options, query)
  // 開いた直後は現在の選択をハイライトする (先頭が選ばれて Enter で値が変わるのを防ぐ)
  const selectedIndex = options.findIndex((option) => option.value === value)
  const initialHighlight = selectedIndex >= 0 ? String(selectedIndex) : undefined

  const handleOpenChange = (nextOpen: boolean) => {
    setOpen(nextOpen)
    // 開き直したときに前回の検索語が残らないようにする
    if (!nextOpen) setQuery("")
  }

  const handleSelect = (nextValue: string) => {
    onValueChange(nextValue)
    handleOpenChange(false)
  }

  return (
    // Dialog 内でもリストのスクロールと入力が効くよう modal にする
    <Popover open={open} onOpenChange={handleOpenChange} modal>
      <PopoverTrigger asChild>
        <Button
          type="button"
          variant="outline"
          role="combobox"
          aria-expanded={open}
          aria-haspopup="listbox"
          disabled={disabled}
          data-placeholder={selected ? undefined : ""}
          className={cn(
            "w-full justify-between px-3 font-normal data-[placeholder]:text-muted-foreground",
            className
          )}
          {...triggerProps}
        >
          <span className="truncate">{selected?.label ?? placeholder}</span>
          <ChevronsUpDownIcon
            className="size-4 shrink-0 opacity-50"
            aria-hidden="true"
          />
        </Button>
      </PopoverTrigger>
      <PopoverContent
        align="start"
        className="w-(--radix-popover-trigger-width) min-w-48 p-0"
      >
        {/* 絞り込みは自前で行うので cmdk の並べ替えは無効にする */}
        <Command
          shouldFilter={false}
          defaultValue={initialHighlight}
          // 検索欄の読み上げ名 (cmdk の非表示ラベルとして使われる)
          label={searchPlaceholder}
        >
          <CommandInput
            value={query}
            onValueChange={setQuery}
            placeholder={searchPlaceholder}
          />
          <CommandList label={LIST_LABEL}>
            <CommandEmpty>{emptyText}</CommandEmpty>
            <CommandGroup>
              {visibleOptions.map((option, index) => (
                <CommandItem
                  key={option.value}
                  // 空文字の value を cmdk が扱えないため、並び順の番号を識別子にする
                  value={String(index)}
                  onSelect={() => handleSelect(option.value)}
                >
                  <span className="truncate">{option.label}</span>
                  <CheckIcon
                    className={cn(
                      "ml-auto",
                      option.value === value ? "opacity-100" : "opacity-0"
                    )}
                    aria-hidden="true"
                  />
                </CommandItem>
              ))}
            </CommandGroup>
          </CommandList>
        </Command>
      </PopoverContent>
    </Popover>
  )
}

export { Combobox }
