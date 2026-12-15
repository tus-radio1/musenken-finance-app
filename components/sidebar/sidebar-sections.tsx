"use client";

import Link from "next/link";
import { Button } from "@/components/ui/button";
import { UserNav, type UserProfile } from "@/components/user-nav";
import { cn } from "@/lib/utils";
import { formatCurrency } from "@/lib/format";
import type { NavItem } from "@/lib/navigation";
import type { SidebarData } from "@/lib/sidebar-types";

// Sections shared by the desktop sidebar (AppSidebar) and the mobile drawer
// (MobileSidebar), so the two cannot drift apart.

type SidebarNavListProps = {
  items: readonly NavItem[];
  pathname: string;
  /** Called after a link is chosen, e.g. to close the mobile drawer. */
  onNavigate?: () => void;
  className?: string;
};

export function SidebarNavList({
  items,
  pathname,
  onNavigate,
  className,
}: SidebarNavListProps) {
  return (
    <nav className={cn("flex-1 px-2 space-y-1 text-sm", className)}>
      {items.map((item) => {
        const Icon = item.icon;
        const active = pathname === item.href;
        return (
          <Link
            key={item.href}
            href={item.href}
            className="block"
            aria-current={active ? "page" : undefined}
            onClick={onNavigate}
          >
            <Button
              variant={active ? "secondary" : "ghost"}
              className={cn(
                "w-full justify-start gap-2 px-3",
                active && "font-semibold",
              )}
            >
              <Icon className="h-4 w-4" aria-hidden="true" />
              <span>{item.label}</span>
            </Button>
          </Link>
        );
      })}
    </nav>
  );
}

export function PendingSubsidyList({
  subsidies,
}: {
  subsidies: SidebarData["pendingSubsidies"];
}) {
  if (subsidies.length === 0) return null;

  return (
    <div className="px-3 py-2 border-t">
      <span className="text-[0.65rem] uppercase tracking-wide text-muted-foreground">
        受付中の支援金
      </span>
      <div className="mt-1 space-y-1">
        {subsidies.map((s) => (
          <div
            key={s.id}
            className="flex items-center justify-between gap-1 text-xs py-1 px-1 rounded hover:bg-muted/50 transition-colors"
          >
            <span className="truncate flex-1" title={s.name ?? undefined}>
              {s.name}
            </span>
            <span className="text-muted-foreground whitespace-nowrap">
              {formatCurrency(Number(s.requested_amount))}
            </span>
          </div>
        ))}
      </div>
    </div>
  );
}

type SidebarAccountProps = {
  roleNames: string[];
  isLoadingRoles: boolean;
  userProfile: UserProfile | null;
};

/** The signed-in user's roles and account menu, pinned to the bottom. */
export function SidebarAccount({
  roleNames,
  isLoadingRoles,
  userProfile,
}: SidebarAccountProps) {
  return (
    <div className="border-t p-4 flex flex-col gap-4 min-h-0 flex-shrink-0">
      <div className="flex-1 overflow-y-auto pr-2 max-h-48 space-y-2">
        {isLoadingRoles ? (
          <span className="text-muted-foreground text-xs">
            役職を取得しています...
          </span>
        ) : roleNames.length > 0 ? (
          <div className="space-y-1">
            <span className="text-[0.7rem] uppercase tracking-wide text-muted-foreground">
              あなたの役職
            </span>
            <div className="flex flex-wrap gap-1 text-xs text-foreground">
              {roleNames.map((name) => (
                <span
                  key={name}
                  className="rounded bg-muted px-2 py-0.5 text-muted-foreground"
                >
                  {name}
                </span>
              ))}
            </div>
          </div>
        ) : (
          <span className="text-muted-foreground text-xs">
            役職は未設定です
          </span>
        )}
      </div>

      {userProfile && (
        <div className="flex items-center gap-2 pt-2 border-t">
          <UserNav user={userProfile} />
          <div className="flex flex-col overflow-hidden">
            <span className="text-sm font-medium truncate">
              {userProfile.full_name}
            </span>
          </div>
        </div>
      )}
    </div>
  );
}
