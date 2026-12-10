import type { ComponentProps, ReactNode } from "react";
import { X } from "lucide-react";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";

const FILTER_BAR_CLASS =
  "flex flex-wrap items-end gap-3 rounded-lg border bg-card p-3 sm:p-4";

type FilterBarProps = {
  /** 絞り込み欄 (FilterField を含む部品) */
  children: ReactNode;
  /** 表示中の件数と全件数。渡すと「N件 / M件中」を出す */
  resultCount?: { shown: number; total: number };
  /** 条件が 1 つでもあるとき true。「条件をクリア」を出す */
  hasActiveFilter?: boolean;
  onClear?: () => void;
  /** 右端の操作 (追加ボタンなど) */
  actions?: ReactNode;
  className?: string;
};

/** 絞り込み画面の共通レイアウト。条件の欄・件数・クリアを同じ並びで出す */
export function FilterBar({
  children,
  resultCount,
  hasActiveFilter = false,
  onClear,
  actions,
  className,
}: FilterBarProps) {
  return (
    <div role="group" aria-label="絞り込み" className={cn(FILTER_BAR_CLASS, className)}>
      {children}
      <div className="ml-auto flex flex-wrap items-center gap-3">
        {resultCount && (
          <p
            className="text-xs text-muted-foreground"
            aria-live="polite"
            data-testid="filter-result-count"
          >
            {resultCount.shown}件 / {resultCount.total}件中
          </p>
        )}
        {hasActiveFilter && onClear && (
          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="h-9 gap-1 text-xs text-muted-foreground"
            onClick={onClear}
          >
            <X className="h-3.5 w-3.5" aria-hidden="true" />
            条件をクリア
          </Button>
        )}
        {actions}
      </div>
    </div>
  );
}

/**
 * 「絞り込む」ボタンで送る GET フォーム版。サーバーで絞る画面
 * (JavaScript なしでも動かしたい画面) が使う。
 */
export function FilterForm({
  className,
  ...props
}: ComponentProps<"form">) {
  return (
    <form
      method="get"
      aria-label="絞り込み"
      className={cn(FILTER_BAR_CLASS, className)}
      {...props}
    />
  );
}
