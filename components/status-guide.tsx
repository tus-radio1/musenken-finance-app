import type { ReactElement, ReactNode } from "react";

export type StatusGuideEntry = {
  key: string;
  badge: ReactNode;
  description: string;
};

type StatusGuideProps = {
  entries: readonly StatusGuideEntry[];
  testId: string;
  className?: string;
};

/**
 * Collapsible list of statuses and their meanings.
 * Uses a native <details> element so it works without client JavaScript.
 */
export function StatusGuide({
  entries,
  testId,
  className,
}: StatusGuideProps): ReactElement {
  return (
    <details
      data-testid={testId}
      className={`group rounded-md border bg-card text-sm ${className ?? ""}`}
    >
      <summary className="flex min-h-11 cursor-pointer select-none items-center gap-2 px-3 py-2 font-medium marker:content-none">
        <span
          aria-hidden="true"
          className="text-muted-foreground transition-transform group-open:rotate-90"
        >
          ▶
        </span>
        ステータスの見方
      </summary>
      <ol className="space-y-2 border-t px-3 py-3">
        {entries.map((entry) => (
          <li
            key={entry.key}
            className="flex flex-col gap-1 sm:flex-row sm:items-start sm:gap-3"
          >
            <span className="flex shrink-0 items-center gap-2 sm:w-40">
              {entry.badge}
            </span>
            <span className="text-muted-foreground">{entry.description}</span>
          </li>
        ))}
      </ol>
    </details>
  );
}
