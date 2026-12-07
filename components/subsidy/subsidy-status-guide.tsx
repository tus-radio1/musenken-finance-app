import type { ReactElement } from "react";
import { StatusBadge } from "@/components/status-badge";
import {
  SUBSIDY_STATUS_DISPLAY,
  isTerminalSubsidyStatus,
} from "@/lib/status-display";

type SubsidyStatusGuideProps = {
  className?: string;
};

const STATUS_ENTRIES = Object.entries(SUBSIDY_STATUS_DISPLAY);

/**
 * Collapsible list of every subsidy status and its meaning, in flow order.
 * Uses a native <details> element so it works without client JavaScript.
 */
export function SubsidyStatusGuide({
  className,
}: SubsidyStatusGuideProps): ReactElement {
  return (
    <details
      data-testid="subsidy-status-guide"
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
        {STATUS_ENTRIES.map(([status, display]) => (
          <li
            key={status}
            className="flex flex-col gap-1 sm:flex-row sm:items-start sm:gap-3"
          >
            <span className="flex shrink-0 items-center gap-2 sm:w-40">
              <StatusBadge status={status} domain="subsidy" />
              {isTerminalSubsidyStatus(status) && (
                <span className="text-xs text-muted-foreground">終了</span>
              )}
            </span>
            <span className="text-muted-foreground">{display.description}</span>
          </li>
        ))}
      </ol>
    </details>
  );
}
