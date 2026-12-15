"use client";

import { usePathname } from "next/navigation";
import { buildNavItems } from "@/lib/navigation";
import type { SidebarData } from "@/lib/sidebar-types";

export function useSidebarData(data: SidebarData) {
  const pathname = usePathname();
  const { roleNames, roleTypes, access, userProfile, pendingSubsidies } = data;

  return {
    pathname,
    roleNames,
    roleTypes,
    access,
    userProfile,
    isLoadingRoles: false,
    pendingSubsidies,
    navItems: buildNavItems({ access, showAuditLogs: data.showAuditLogs }),
  };
}
