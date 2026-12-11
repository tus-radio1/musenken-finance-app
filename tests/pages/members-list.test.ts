import { isValidElement, type ReactElement, type ReactNode } from "react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { MemberRow } from "@/components/members-table";
import { createSupabaseMock } from "../helpers/supabase-mock";

// Issue #88: the system 会計 account is excluded by ID, never by role.
const SYSTEM_ACCOUNT_ID = "99999999-9999-4999-8999-999999999999";
const ACCOUNTING_ONLY_MEMBER_ID = "11111111-1111-4111-8111-111111111111";
const PLAIN_MEMBER_ID = "22222222-2222-4222-8222-222222222222";
let db: ReturnType<typeof createSupabaseMock>;

vi.mock("server-only", () => ({}));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client }),
  getCurrentRoles: async () => ({ isTier7: false }),
}));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => SYSTEM_ACCOUNT_ID }));
vi.mock("@/components/members-table", () => ({ MembersTable: () => null }));
const { default: MembersPage } = await import("@/app/(authenticated)/members/page");
const { MembersTable } = await import("@/components/members-table");

function findMembers(node: ReactNode): MemberRow[] | null {
  if (!isValidElement(node)) return null;
  if (node.type === MembersTable) return (node as ReactElement<{ members: MemberRow[] }>).props.members;
  const children = (node.props as { children?: ReactNode }).children;
  for (const child of Array.isArray(children) ? children.flat() : [children]) {
    const found = findMembers(child);
    if (found) return found;
  }
  return null;
}

const profile = (id: string, name: string) => ({ id, name, student_number: null, grade: 1 });

beforeEach(() => {
  db = createSupabaseMock((call) => {
    if (call.table === "profiles") {
      return { data: [
        profile(SYSTEM_ACCOUNT_ID, "System"),
        profile(ACCOUNTING_ONLY_MEMBER_ID, "Treasurer"),
        profile(PLAIN_MEMBER_ID, "Plain"),
      ] };
    }
    // The system account holds no roles in production; the treasurer holds only 会計.
    return { data: [{ user_id: ACCOUNTING_ONLY_MEMBER_ID, roles: { name: "会計", accounting_group_id: null } }] };
  });
});

describe("members list", () => {
  it("lists a real member who holds only the 会計 role", async () => {
    const members = findMembers(await MembersPage());

    expect(members?.find((member) => member.id === ACCOUNTING_ONLY_MEMBER_ID)).toMatchObject({
      name: "Treasurer",
      roles: "会計",
    });
  });

  it("excludes the system account by ID even though it has no roles", async () => {
    const members = findMembers(await MembersPage());

    expect(members?.map((member) => member.id)).toEqual([ACCOUNTING_ONLY_MEMBER_ID, PLAIN_MEMBER_ID]);
  });
});
