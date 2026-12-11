import { isValidElement, type ReactElement, type ReactNode } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { buildMemberOptions } from "@/lib/member-options";
import { ACCOUNTING_USER_ID_FALLBACK } from "@/lib/system-config.shared";
import { createSupabaseMock } from "../helpers/supabase-mock";

// Issue #204: the 会計 account on /subsidies/manage must come from system_config.
const DB_ACCOUNTING_ID = "99999999-9999-4999-8999-999999999999";
const MEMBER_ID = "11111111-1111-4111-8111-111111111111";
let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client }),
  getCurrentRoles: async () => buildRoleAccess([{ name: "会計", type: "accounting", accountingGroupId: null }]),
}));
vi.mock("@/lib/system-config", () => ({
  getAccountingUserId: async () => DB_ACCOUNTING_ID,
  isSubsidyPurchaseEnabled: async () => false,
}));
vi.mock("@/lib/subsidies-data", () => ({
  readAllSubsidies: async () => ({ data: [], isAdmin: false }),
  readProfilesList: async () => ({ data: [{ id: MEMBER_ID, name: "Member" }] }),
}));
vi.mock("@/app/(authenticated)/subsidies/manage/client-page", () => ({
  SubsidiesManageClientPage: () => null,
}));
const { default: SubsidiesManagePage } = await import("@/app/(authenticated)/subsidies/manage/page");
const { SubsidiesManageClientPage } = await import("@/app/(authenticated)/subsidies/manage/client-page");

type ClientProps = { accountingUserId: string; profiles: { id: string; name: string }[] };

/** Depth-first search of the returned element tree for the client page. */
function findClientPage(node: ReactNode): ReactElement<ClientProps> | null {
  if (!isValidElement(node)) return null;
  if (node.type === SubsidiesManageClientPage) return node as ReactElement<ClientProps>;
  const children = (node.props as { children?: ReactNode }).children;
  for (const child of Array.isArray(children) ? children.flat() : [children]) {
    const found = findClientPage(child);
    if (found) return found;
  }
  return null;
}

beforeEach(() => {
  db = createSupabaseMock((call) => {
    if (call.table === "fiscal_years") return { data: [{ year: 2026, is_current: true }] };
    return { data: [] };
  });
});

describe("subsidy manage accounting user", () => {
  it("passes the system_config accounting ID to the client page, not the env/fallback value", async () => {
    const page = await SubsidiesManagePage({ searchParams: Promise.resolve({}) });
    const props = findClientPage(page)?.props;

    expect(DB_ACCOUNTING_ID).not.toBe(ACCOUNTING_USER_ID_FALLBACK);
    expect(props?.accountingUserId).toBe(DB_ACCOUNTING_ID);
  });

  it("lists the DB accounting ID first as 会計 in the applicant options", async () => {
    const page = await SubsidiesManagePage({ searchParams: Promise.resolve({}) });
    const props = findClientPage(page)?.props;

    const options = buildMemberOptions(props?.profiles ?? [], props?.accountingUserId ?? "");
    expect(options[0]).toEqual({ value: DB_ACCOUNTING_ID, label: "会計" });
    expect(options.map((option) => option.value)).not.toContain(ACCOUNTING_USER_ID_FALLBACK);
    expect(options[1]).toEqual({ value: MEMBER_ID, label: "Member" });
  });
});
