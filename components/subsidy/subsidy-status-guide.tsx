import type { ReactElement } from "react";
import { StatusBadge } from "@/components/status-badge";
import { StatusGuide } from "@/components/status-guide";
import { SUBSIDY_STATUS_DISPLAY } from "@/lib/status-display";

type SubsidyStatusGuideProps = {
  className?: string;
};

const ENTRIES = Object.entries(SUBSIDY_STATUS_DISPLAY).map(
  ([status, display]) => ({
    key: status,
    badge: <StatusBadge status={status} domain="subsidy" />,
    description: display.description,
  }),
);

/** Collapsible list of every subsidy status and its meaning, in flow order. */
export function SubsidyStatusGuide({
  className,
}: SubsidyStatusGuideProps): ReactElement {
  return (
    <StatusGuide
      entries={ENTRIES}
      testId="subsidy-status-guide"
      className={className}
    />
  );
}
