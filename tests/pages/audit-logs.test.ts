import { renderToStaticMarkup } from "react-dom/server";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { buildRoleAccess } from "@/lib/roles/parse";
import { createSupabaseMock } from "../helpers/supabase-mock";

const ACTOR = "11111111-1111-4111-8111-111111111111";
const ACCOUNTING_ID = "22222222-2222-4222-8222-222222222222";
let role = "会計";
let failRead = false;
let source = "legacy";
let actorKind = "user";
let actorLabel: string | null = null;
let changedBy: string | null = ACTOR;
let recordId = "record-1";
let tableName = "transactions";
let action = "UPDATE";
let oldData: Record<string, unknown> | null = { description: "before", amount: 100, unchanged: "same" };
let newData: Record<string, unknown> | null = { description: "<script>alert(1)</script>", amount: 200, unchanged: "same" };
let db: ReturnType<typeof createSupabaseMock>;
vi.mock("@/lib/auth/context", () => ({
  getCurrentUser: async () => ({ supabase: db.client }),
  getCurrentRoles: async () => buildRoleAccess([{ name: role, type: "general", accountingGroupId: null }]),
}));
vi.mock("next/navigation", () => ({ redirect: vi.fn() }));
vi.mock("@/lib/system-config", () => ({ getAccountingUserId: async () => ACCOUNTING_ID }));
const { default: AuditLogsPage } = await import("@/app/(authenticated)/audit-logs/page");

beforeEach(() => {
  role = "会計";
  failRead = false;
  source = "legacy";
  actorKind = "user";
  actorLabel = null;
  changedBy = ACTOR;
  recordId = "record-1";
  tableName = "transactions";
  action = "UPDATE";
  oldData = { description: "before", amount: 100, unchanged: "same" };
  newData = { description: "<script>alert(1)</script>", amount: 200, unchanged: "same" };
  db = createSupabaseMock((call) => {
    if (failRead) return { error: { message: "unavailable" } };
    if (call.table === "profiles") return { data: [{ id: ACTOR, name: "Deleted actor", deleted_at: "2026-10-24" }] };
    return { data: [{
      id: "log-1", table_name: tableName, record_id: recordId, action,
      changed_by: changedBy, changed_at: "2026-10-24T15:00:00Z", source, actor_kind: actorKind,
      actor_label: actorLabel,
      old_data: oldData,
      new_data: newData,
    }], count: 101 };
  });
});

async function render(params: Record<string, string> = {}): Promise<string> {
  return renderToStaticMarkup(await AuditLogsPage({ searchParams: Promise.resolve(params) }));
}

describe("audit logs server page", () => {
  it("denies members before reading audit logs or profiles", async () => {
    role = "member";
    expect(await render()).toContain("アクセス権限がありません");
    expect(db.calls).toHaveLength(0);
  });
  it("rejects malformed search params before querying", async () => {
    expect(await render({ page: "-1" })).toContain("検索条件が不正です");
    expect(db.calls).toHaveLength(0);
  });
  it("queries a bounded page with all filters and deterministic descending order", async () => {
    const html = await render({ page: "2", table: "transactions", action: "UPDATE", actor: ACTOR, from: "2026-10-25", to: "2026-10-25" });
    expect(db.calls.find((call) => call.table === "audit_logs")?.filters).toEqual([
      { method: "eq", args: ["table_name", "transactions"] },
      { method: "eq", args: ["action", "UPDATE"] },
      { method: "eq", args: ["changed_by", ACTOR] },
      { method: "gte", args: ["changed_at", "2026-10-24T15:00:00.000Z"] },
      { method: "lt", args: ["changed_at", "2026-10-25T15:00:00.000Z"] },
      { method: "order", args: ["changed_at", { ascending: false }] },
      { method: "order", args: ["id", { ascending: false }] },
      { method: "range", args: [50, 99] },
    ]);
    expect(html).toContain("全 101 件・2 / 3 ページ");
    expect(html).toContain("前へ");
    expect(html).toContain("次へ");
  });
  it("applies the break-glass filter as a JSON equality on new_data", async () => {
    await render({ actor: ACTOR, flag: "break_glass" });
    const filters = db.calls.find((call) => call.table === "audit_logs")?.filters ?? [];
    const actorIndex = filters.findIndex((filter) => filter.args[0] === "changed_by");
    expect(filters[actorIndex + 1]).toEqual({ method: "eq", args: ["new_data->>break_glass", "admin_self_row_correction"] });
  });
  it("does not add the break-glass filter by default", async () => {
    await render();
    const filters = db.calls.find((call) => call.table === "audit_logs")?.filters ?? [];
    expect(filters.some((filter) => filter.args[0] === "new_data->>break_glass")).toBe(false);
  });
  it("rejects an unknown flag before querying", async () => {
    expect(await render({ flag: "x" })).toContain("検索条件が不正です");
    expect(db.calls).toHaveLength(0);
  });
  it("highlights marked rows with a review badge and approval summary", async () => {
    oldData = { description: "own", approval_status: "pending", approved_by: null, created_by: ACTOR };
    newData = { description: "own", approval_status: "approved", approved_by: ACTOR, created_by: ACTOR, break_glass: "admin_self_row_correction" };

    const html = await render();

    expect(html).toContain('data-break-glass="true"');
    expect(html).toContain("要確認：管理者の自己修正");
    expect(html).toContain("承認ステータス: 受付中 → 承認済");
    expect(html).toContain("承認者: （なし） → Deleted actor");
    expect(html).not.toContain("実行前の記録");
  });
  it("does not highlight unmarked rows", async () => {
    const html = await render();

    expect(html).not.toContain("data-break-glass");
    expect(html).not.toContain("要確認：管理者の自己修正");
  });
  it("labels legacy intent rows as 実行前の記録", async () => {
    oldData = null;
    newData = { description: "own", break_glass: "admin_self_row_correction", phase: "intent" };

    const html = await render();

    expect(html).toContain("要確認：管理者の自己修正");
    expect(html).toContain("実行前の記録");
  });
  it("renders the 確認対象 filter with the current value selected", async () => {
    const html = await render({ flag: "break_glass" });

    expect(html).toMatch(/<label[^>]*for="audit-flag"[^>]*>確認対象<\/label>/);
    expect(html).toContain('<option value="break_glass" selected="">管理者の自己修正（要確認）</option>');
    expect(await render()).toContain('<option value="break_glass">管理者の自己修正（要確認）</option>');
  });
  it("keeps the GET form wiring of the actor filter: hidden actor input and the selected label", async () => {
    const all = await render();
    expect(all).toContain('role="combobox"');
    expect(all).toContain('<input type="hidden" name="actor" value=""/>');

    const selected = await render({ actor: ACTOR });
    expect(selected).toContain(`<input type="hidden" name="actor" value="${ACTOR}"/>`);
    expect(selected).toContain("Deleted actor（削除済み）");
  });
  it("resolves deleted actors and renders literal text with changed keys only", async () => {
    // 変更者の候補は閉じたポップオーバー内にあるので、選択中の変更者として表示を確認する
    const html = await render({ actor: ACTOR });
    expect(db.calls.find((call) => call.table === "profiles")?.filters).not.toContainEqual({ method: "is", args: ["deleted_at", null] });
    expect(html).toContain("Deleted actor");
    expect(html).toContain("（削除済み）");
    expect(html).toContain("&lt;script&gt;alert(1)&lt;/script&gt;");
    expect(html).not.toContain("<script>");
    expect(html).toContain("変更内容（2 項目）");
    expect(html).not.toContain("unchanged");
    expect(html).toContain("2026/10/25 00:00:00");
    expect(html).toContain(">legacy</span>");
  });
  it("labels service actors with no user ID", async () => {
    changedBy = null;
    actorKind = "service";
    source = "db_trigger";

    const html = await render();

    expect(html).toContain("サービス");
    expect(html).not.toContain(">legacy</span>");
  });
  it("labels fixed system actors and renders arbitrary text record IDs safely", async () => {
    changedBy = null;
    actorKind = "system";
    actorLabel = "update-fiscal-year";
    source = "db_trigger";
    recordId = "FY 2027 / <config-key>";

    const html = await render();

    expect(html).toContain("システム (update-fiscal-year)");
    expect(html).toContain("FY 2027 / &lt;config-key&gt;");
    expect(html).not.toContain("FY 2027 / <config-key>");
  });
  it("renders password reset requests as profile updates with their operator and target", async () => {
    const targetId = "22222222-2222-4222-8222-222222222222";
    tableName = "profiles";
    action = "UPDATE";
    source = "db_rpc";
    changedBy = ACTOR;
    recordId = targetId;
    oldData = null;
    newData = { event: "password_reset_requested", target_user_id: targetId };

    const html = await render({ table: "profiles", action: "UPDATE", actor: ACTOR });

    expect(html).toContain("Deleted actor");
    expect(html).toContain("部員");
    expect(html).toContain("更新");
    expect(html).toContain(`パスワードリセット要求 / ${targetId}`);
    expect(html).toContain("パスワードリセット要求は実行前に記録され、成功を保証するものではありません。");
    const filters = db.calls.find((call) => call.table === "audit_logs")?.filters;
    expect(filters).toContainEqual({ method: "eq", args: ["table_name", "profiles"] });
    expect(filters).toContainEqual({ method: "eq", args: ["action", "UPDATE"] });
    expect(filters).toContainEqual({ method: "eq", args: ["changed_by", ACTOR] });
  });
  it("keeps the explicit submit form with labelled fields so it works without JavaScript", async () => {
    const html = await render({ table: "profiles", action: "UPDATE", from: "2026-10-01", to: "2026-10-31" });

    expect(html).toContain('method="get"');
    expect(html).toContain('action="/audit-logs"');
    for (const [id, label] of [
      ["audit-table", "対象"],
      ["audit-action", "操作"],
      ["audit-actor", "変更者"],
      ["audit-from", "開始日"],
      ["audit-to", "終了日"],
    ]) {
      expect(html).toMatch(new RegExp(`<label[^>]*for="${id}"[^>]*>${label}</label>`));
    }
    expect(html).toContain('<option value="profiles" selected="">部員</option>');
    expect(html).toContain('<option value="UPDATE" selected="">更新</option>');
    expect(html).toContain('name="from"');
    expect(html).toContain('value="2026-10-01"');
    expect(html).toContain('value="2026-10-31"');
    expect(html).toContain("絞り込む");
    expect(html).toContain('href="/audit-logs"');
  });
  it("offers filters for all ten audited tables", async () => {
    const html = await render();

    for (const [table, label] of Object.entries({
      transactions: "取引",
      subsidy_items: "支援金",
      profiles: "部員",
      budgets: "予算",
      accounting_groups: "会計グループ",
      fiscal_years: "会計年度",
      roles: "役職",
      user_roles: "役職割当",
      financial_accounts: "財布",
      system_config: "システム設定",
    })) {
      expect(html).toContain(`<option value="${table}">${label}</option>`);
    }
  });
  it("shows a recoverable error when reads fail", async () => {
    failRead = true;
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      expect(await render()).toContain("変更履歴を取得できませんでした");
    } finally {
      log.mockRestore();
    }
  });
});
