"use client";

import { useSidebarDataContext } from "@/components/sidebar-data-provider";
import {
  PendingSubsidyList,
  SidebarAccount,
  SidebarNavList,
} from "@/components/sidebar/sidebar-sections";

export function AppSidebar() {
  const {
    pathname,
    roleNames,
    userProfile,
    isLoadingRoles,
    pendingSubsidies,
    navItems,
  } = useSidebarDataContext();

  return (
    <aside className="hidden md:flex md:flex-col md:w-56 border-r bg-background">
      <div className="h-16 flex items-center px-4 border-b font-bold text-lg">
        無線研会計班
      </div>
      <SidebarNavList items={navItems} pathname={pathname} className="py-4" />
      <PendingSubsidyList subsidies={pendingSubsidies} />
      <SidebarAccount
        roleNames={roleNames}
        isLoadingRoles={isLoadingRoles}
        userProfile={userProfile}
      />
    </aside>
  );
}
