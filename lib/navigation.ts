import {
  FileText,
  HandCoins,
  History,
  Home,
  List,
  PieChart,
  Settings,
  UserCog,
  Users,
  Vault,
  Wallet,
} from "lucide-react";
import type { LucideIcon } from "lucide-react";
import {
  canManageCashCounts,
  canManageFinancialAccounts,
  canManageMembers,
  canManageSubsidies,
  canViewBudgetPage,
  canViewLedger,
  canViewMembers,
} from "@/lib/roles/permissions";
import type { RoleAccessContext } from "@/lib/roles/types";

export type NavItem = {
  href: string;
  label: string;
  icon: LucideIcon;
  /** Also shown in the mobile bottom navigation (below `md`). */
  inBottomNav: boolean;
};

type NavDefinition = NavItem & {
  /** Omitted for entries every signed-in user sees. */
  isVisible?: (context: NavContext) => boolean;
};

export type NavContext = {
  access: RoleAccessContext;
  showAuditLogs: boolean;
};

// The single list of navigation entries, in display order. The desktop
// sidebar, the mobile drawer and the bottom navigation all derive from it.
// Visibility uses the same lib/roles/permissions checks as the pages and
// Server Actions behind each link.
const NAV_DEFINITIONS: readonly NavDefinition[] = [
  { href: "/", label: "ホーム", icon: Home, inBottomNav: true },
  { href: "/applications", label: "経費申請", icon: FileText, inBottomNav: false },
  { href: "/subsidies", label: "支援金申請", icon: HandCoins, inBottomNav: false },
  {
    href: "/ledger",
    label: "出納帳",
    icon: List,
    inBottomNav: true,
    isVisible: ({ access }) => canViewLedger(access),
  },
  {
    href: "/members",
    label: "部員情報",
    icon: Users,
    inBottomNav: true,
    isVisible: ({ access }) => canViewMembers(access),
  },
  {
    href: "/budget",
    label: "予算管理",
    icon: PieChart,
    inBottomNav: false,
    isVisible: ({ access }) => canViewBudgetPage(access),
  },
  {
    href: "/cash-box",
    label: "金庫の枚数",
    icon: Vault,
    inBottomNav: false,
    isVisible: ({ access }) => canManageCashCounts(access),
  },
  {
    href: "/subsidies/manage",
    label: "支援金管理",
    icon: HandCoins,
    inBottomNav: false,
    isVisible: ({ access }) => canManageSubsidies(access),
  },
  {
    href: "/members/manage",
    label: "部員管理",
    icon: UserCog,
    inBottomNav: false,
    isVisible: ({ access }) => canManageMembers(access),
  },
  {
    href: "/admin/financial-accounts",
    label: "財布の管理",
    icon: Wallet,
    inBottomNav: false,
    isVisible: ({ access }) => canManageFinancialAccounts(access),
  },
  {
    href: "/audit-logs",
    label: "変更履歴",
    icon: History,
    inBottomNav: false,
    isVisible: ({ showAuditLogs }) => showAuditLogs,
  },
  { href: "/settings", label: "設定", icon: Settings, inBottomNav: false },
];

/** The navigation entries the signed-in user may open, in display order. */
export function buildNavItems(context: NavContext): NavItem[] {
  return NAV_DEFINITIONS.filter(
    ({ isVisible }) => isVisible === undefined || isVisible(context),
  ).map(({ href, label, icon, inBottomNav }) => ({ href, label, icon, inBottomNav }));
}

/** The subset of `items` shown in the mobile bottom navigation. */
export function bottomNavItems(items: readonly NavItem[]): NavItem[] {
  return items.filter((item) => item.inBottomNav);
}
