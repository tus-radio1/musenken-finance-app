import type { ReactNode } from "react";
import { cn } from "@/lib/utils";

/**
 * List screens switch from cards to a table at Tailwind `xl` (1280px), while
 * the navigation switches at `md` (768px). Between the two the sidebar and
 * the card list appear together on purpose: the sidebar takes 224px, and the
 * list tables (8-9 columns) need about 1000px of content width, which they
 * only get from `xl` up. See docs/manual/project-status/ui-design.md.
 *
 * The class strings are literal so Tailwind's source scan keeps them.
 */
export const LIST_VIEW_CLASS = {
  /** Shown below `xl`: card lists and controls that only cards need. */
  cards: "xl:hidden",
  /** Shown from `xl` up: the desktop table. */
  table: "hidden xl:block",
} as const;

type ResponsiveListProps = {
  /** The card layout shown below `xl`. */
  cards: ReactNode;
  /** The table layout shown from `xl` up. */
  table: ReactNode;
  /** Extra classes for the card wrapper; it already stacks cards with `space-y-3`. */
  cardsClassName?: string;
  /** Extra classes for the table wrapper. */
  tableClassName?: string;
};

/**
 * Renders a list's card and table layouts and shows the one that fits the
 * viewport. Only the breakpoint and the wrappers are shared; the cards and
 * the table stay domain-specific.
 */
export function ResponsiveList({
  cards,
  table,
  cardsClassName,
  tableClassName,
}: ResponsiveListProps) {
  return (
    <>
      <div
        data-slot="responsive-list-cards"
        className={cn(LIST_VIEW_CLASS.cards, "space-y-3", cardsClassName)}
      >
        {cards}
      </div>
      <div
        data-slot="responsive-list-table"
        className={cn(LIST_VIEW_CLASS.table, tableClassName)}
      >
        {table}
      </div>
    </>
  );
}
