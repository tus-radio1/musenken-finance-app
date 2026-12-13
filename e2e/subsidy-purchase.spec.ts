import { test, expect, type Page } from "@playwright/test";
import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createServerClient } from "@supabase/ssr";
import type { Database } from "../lib/database.types";
import { authPath, localAdmin, groups, setupMetadata, uniqueDescription, seedExpense, openLedger, transactionRow, type UserRole } from "./support";

async function flag(enabled: boolean): Promise<void> {
  const { error } = await localAdmin().from("system_config").update({ value: String(enabled) }).eq("key", "subsidy_linked_ledger_enabled");
  if (error) throw error;
}
async function actor(role: UserRole) {
  // The local-only guard validates both public and service origins first.
  localAdmin();
  const state = JSON.parse(await readFile(authPath(role), "utf8")) as { cookies: { name: string; value: string }[] };
  return createServerClient<Database>(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
    cookies: { getAll: () => state.cookies, setAll: () => {} },
  });
}
type SeedOverrides = Partial<Database["public"]["Tables"]["subsidy_items"]["Insert"]>;
async function seedItem(name: string, requestedAmount = 15000, overrides: SeedOverrides = {}): Promise<string> {
  const metadata = await setupMetadata();
  const id = randomUUID();
  const { error } = await localAdmin().from("subsidy_items").insert({
    id, category: "activity", term: 1, expense_type: "equipment", name, requested_amount: requestedAmount, approved_amount: 10000,
    applicant_id: metadata.userIds.memberA, accounting_group_id: groups.team.id, fiscal_year_id: metadata.fiscalYear,
    status: "approved", ledger_mode: "linked", filing_locked: false, justification: "PR5 local E2E", ...overrides,
  });
  if (error) throw error;
  return id;
}
async function createPurchase(name: string, owner: UserRole = "memberA") {
  const metadata = await setupMetadata();
  const itemId = await seedItem(name);
  if (owner !== "memberA") {
    const { error } = await localAdmin().from("subsidy_items").update({ applicant_id: metadata.userIds[owner] }).eq("id", itemId);
    if (error) throw error;
  }
  const receiptPath = `${metadata.userIds[owner]}/${randomUUID()}.pdf`;
  const { error: uploadError } = await localAdmin().storage.from("receipts").upload(receiptPath, await readFile("e2e/fixtures/receipt.pdf"), { contentType: "application/pdf" });
  if (uploadError) throw uploadError;
  const { data: item, error } = await localAdmin().from("subsidy_items").select("id, status, version").eq("id", itemId).single();
  if (error || !item) throw error;
  const transactionId = randomUUID();
  const client = await actor(owner);
  const { error: rpcError } = await client.rpc("record_subsidy_purchase", {
    p_transaction_id: transactionId,
    p_purchase: { date: metadata.date, amount: 15000, accounting_group_id: groups.team.id, description: name, receipt_url: receiptPath, remarks: null },
    p_allocations: [{ subsidy_item_id: itemId, allocated_amount: 12000 }], p_expected_items: [item],
  });
  if (rpcError) throw rpcError;
  return { transactionId, itemId };
}
async function expectedState(transactionId: string, itemId: string) {
  const admin = localAdmin();
  const [{ data: tx, error: txError }, { data: item, error: itemError }] = await Promise.all([
    admin.from("transactions").select("id, version, approval_status").eq("id", transactionId).single(),
    admin.from("subsidy_items").select("id, version, status").eq("id", itemId).single(),
  ]);
  if (!tx || !item || txError || itemError) throw txError ?? itemError;
  return { tx, item };
}
async function approve(transactionId: string, itemId: string): Promise<void> {
  const state = await expectedState(transactionId, itemId);
  const { error } = await (await actor("accounting")).rpc("decide_linked_purchase", {
    p_transaction_id: transactionId, p_expected_tx_version: state.tx.version, p_decision: "approve",
    p_financial_account_id: (await setupMetadata()).financialAccountId, p_expected_items: [state.item], p_receipt_confirmations: [], p_reason: "",
  });
  if (error) throw error;
}
// subsidy_item_links is readable by API roles only through RLS, so count through a signed-in actor.
async function purchaseLinkCount(transactionId: string, role: UserRole = "accounting"): Promise<number> {
  const { data, error } = await (await actor(role)).from("subsidy_item_links").select("id").eq("transaction_id", transactionId);
  if (error) throw error;
  return data?.length ?? 0;
}
async function editMenu(page: Page, name: string, operation: "編集" | "削除"): Promise<void> {
  await transactionRow(page, name).getByRole("button", { name: "メニューを開く" }).click();
  await page.getByRole("menuitem", { name: operation, exact: true }).click();
}

test.describe("subsidy purchase application path", () => {
  test.use({ storageState: authPath("accounting") });
  test.beforeAll(async () => { await flag(true); });
  test.afterAll(async () => {
    await flag(false);
    const { data, error } = await localAdmin().from("system_config").select("value").eq("key", "subsidy_linked_ledger_enabled").single();
    expect(error).toBeNull(); expect(data?.value).toBe("false");
  });

  test("applicant records a mixed receipt with explicit allocation and required receipt", async ({ browser }) => {
    const name = uniqueDescription("purchase applicant");
    await seedItem(name);
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const page = await context.newPage();
    await page.goto("/subsidies");
    await page.getByRole("region", { name: "支援金の購入登録" }).locator("div.rounded").filter({ hasText: name }).getByRole("button", { name: "購入を記録" }).click();
    const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
    await expect(dialog.getByLabel("金額 (円)", { exact: true })).toHaveValue("");
    await dialog.getByLabel("金額 (円)", { exact: true }).fill("15000");
    await dialog.getByRole("spinbutton", { name: "内訳金額 1", exact: true }).fill("12000");
    await expect(dialog.getByText("支援金対象外の経費:", { exact: false })).toContainText("3,000");
    await dialog.locator('input[type="file"]').setInputFiles("e2e/fixtures/receipt.pdf");
    await dialog.getByRole("button", { name: "登録する", exact: true }).click();
    await expect(dialog).not.toBeVisible();
    const { data } = await localAdmin().from("transactions").select("id, amount, approval_status").eq("description", `[支援金] ${name}`).single();
    expect(data?.amount).toBe(-15000); expect(data?.approval_status).toBe("pending");
    const { data: links } = await (await actor("memberA")).from("subsidy_item_links").select("allocated_amount").eq("transaction_id", data!.id);
    expect(links?.map((i) => i.allocated_amount)).toEqual([12000]);
    await context.close();
  });

  test("applicant ticks own items in the 経費申請 checklist and files a mixed receipt", async ({ browser }) => {
    const first = uniqueDescription("checklist first");
    const second = uniqueDescription("checklist second");
    const inProgress = uniqueDescription("checklist in progress");
    const receiptReceived = uniqueDescription("checklist receipt received");
    const otherGroup = uniqueDescription("checklist other group");
    const description = uniqueDescription("checklist receipt");
    const firstId = await seedItem(first);
    const secondId = await seedItem(second);
    await seedItem(inProgress, 15000, { status: "application_in_progress" });
    await seedItem(receiptReceived, 15000, { status: "receipt_received" });
    await seedItem(otherGroup, 15000, { accounting_group_id: groups.open.id });
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const page = await context.newPage();
    try {
      await page.goto("/applications");
      await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
      const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
      const panel = dialog.getByRole("group", { name: "あなたの支援金申請（この領収書に含まれる品目を選択）" });
      const entry = (name: string) => panel.getByRole("listitem").filter({ hasText: name });
      const groupSelect = dialog.getByRole("combobox", { name: "会計グループ", exact: true });

      // Listed before any group is chosen. A 申請中 item (before the review) is linkable with a
      // notice (#215); an item whose receipt was already received is greyed out with the reason.
      await expect(groupSelect).toContainText("グループを選択してください");
      await expect(entry(first).getByRole("checkbox")).toBeEnabled();
      await expect(entry(inProgress).getByRole("checkbox")).toBeEnabled();
      await expect(entry(inProgress)).toContainText("審査前の品目です。支援金が出なかった場合、この購入は部費で負担します");
      await expect(entry(first)).not.toContainText("審査前の品目です");
      await expect(entry(receiptReceived).getByRole("checkbox")).toBeDisabled();
      await expect(entry(receiptReceived)).toContainText("領収書受領済のため会計に相談してください");

      // Ticking an item picks its group; items of the other group become unavailable.
      await entry(first).getByRole("checkbox").check();
      await expect(groupSelect).toContainText(groups.team.name);
      await expect(entry(otherGroup).getByRole("checkbox")).toBeDisabled();
      await expect(entry(otherGroup)).toContainText("会計グループが違うため別の経費申請に分けてください");
      await entry(second).getByRole("checkbox").check();

      // The actual price is never prefilled.
      await expect(panel.getByLabel(`内訳金額（${first}）`)).toHaveValue("");
      await expect(panel.getByLabel(`内訳金額（${second}）`)).toHaveValue("");
      await dialog.getByLabel("金額 (円)", { exact: true }).fill("15000");
      await dialog.getByLabel("概要", { exact: true }).fill(description);
      await panel.getByLabel(`内訳金額（${first}）`).fill("8000");
      await panel.getByLabel(`内訳金額（${second}）`).fill("4000");
      await expect(panel.getByText("支援金対象外の経費:", { exact: false })).toContainText("3,000");
      await dialog.locator('input[type="file"]').setInputFiles("e2e/fixtures/receipt.pdf");
      await dialog.getByRole("button", { name: "登録する", exact: true }).click();
      await expect(dialog).not.toBeVisible();

      const { data: tx } = await localAdmin().from("transactions").select("id, amount, approval_status, accounting_group_id").eq("description", description).single();
      expect(tx).toMatchObject({ amount: -15000, approval_status: "pending", accounting_group_id: groups.team.id });
      const { data: links } = await (await actor("memberA")).from("subsidy_item_links").select("subsidy_item_id, allocated_amount, role").eq("transaction_id", tx!.id);
      expect(links?.map((l) => [l.subsidy_item_id, l.allocated_amount, l.role]).sort()).toEqual([[firstId, 8000, "purchase"], [secondId, 4000, "purchase"]].sort());
    } finally { await context.close(); }
  });

  test("manager attaches an existing expense and preserves its approval", async ({ page }) => {
    const name = uniqueDescription("attach existing");
    await seedItem(name);
    const expense = uniqueDescription("existing approved expense");
    const txId = await seedExpense("memberA", expense);
    const metadata = await setupMetadata();
    const { error } = await localAdmin().from("transactions").update({ receipt_url: `${metadata.userIds.memberA}/existing.pdf`, approval_status: "approved", approved_by: metadata.userIds.accounting, approved_at: new Date().toISOString() }).eq("id", txId);
    expect(error).toBeNull();
    await page.goto("/subsidies/manage");
    await page.getByRole("button", { name: `既存の経費申請を紐付け（${name}）`, exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "既存の経費申請を紐付け", exact: true });
    await dialog.getByLabel("概要で検索").fill(expense);
    await dialog.getByRole("button", { name: "検索する" }).click();
    await dialog.getByRole("button", { name: "この経費を選択" }).click();
    await dialog.getByRole("spinbutton", { name: "内訳金額 1", exact: true }).fill("1000");
    await dialog.getByRole("checkbox", { name: "取引の承認は保持されます。領収書と内訳を確認しました" }).check();
    await dialog.getByRole("button", { name: "紐付ける", exact: true }).click();
    await expect(dialog).not.toBeVisible();
    expect((await localAdmin().from("transactions").select("approval_status, approved_by").eq("id", txId).single()).data).toMatchObject({ approval_status: "approved", approved_by: metadata.userIds.accounting });
  });

  for (const viewport of [{ width: 1440, height: 1000 }, { width: 412, height: 915 }]) {
    test(`approves with wallet and optional combined confirmation at width ${viewport.width}`, async ({ page }) => {
      const name = uniqueDescription(`combined ${viewport.width}`);
      const { transactionId, itemId } = await createPurchase(name);
      await page.setViewportSize(viewport);
      await openLedger(page, groups.team.name);
      const row = viewport.width > 1000 ? transactionRow(page, name) : page.locator('[data-slot="collapsible"]').filter({ hasText: name });
      await row.getByRole("button", { name: "承認する", exact: true }).click();
      const dialog = page.getByRole("dialog", { name: "支援金の購入を承認" });
      await dialog.getByLabel("財布", { exact: true }).selectOption((await setupMetadata()).financialAccountId);
      const confirmation = dialog.getByRole("checkbox", { name: `領収書を確認済みにする（${name}）` });
      await expect(confirmation).not.toBeChecked();
      await confirmation.check();
      await dialog.getByRole("checkbox", { name: "申請額より購入合計が少ない場合、一部購入であることを確認しました" }).check();
      await dialog.getByRole("button", { name: "実行する", exact: true }).click();
      await expect(dialog).not.toBeVisible();
      const state = await expectedState(transactionId, itemId);
      expect(state.tx.approval_status).toBe("approved"); expect(state.item.status).toBe("receipt_received");
    });
  }

  test("stale versions close the dialog and ask for a fresh confirmation", async ({ page }) => {
    const name = uniqueDescription("purchase stale");
    const { itemId } = await createPurchase(name);
    await openLedger(page, groups.team.name);
    await transactionRow(page, name).getByRole("button", { name: "承認する", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "支援金の購入を承認" });
    const { error } = await localAdmin().from("subsidy_items").update({ remarks: "concurrent edit" }).eq("id", itemId);
    expect(error).toBeNull();
    // A list refresh must not silently replace the open confirmation's expectations.
    const [refresh] = await Promise.all([
      page.waitForResponse((response) => response.request().method() === "POST" && response.url().includes("/ledger") && !!response.request().headers()["next-action"]),
      page.evaluate(() => window.dispatchEvent(new Event("ledger-refresh"))),
    ]);
    await refresh.finished();
    await page.evaluate(() => new Promise<void>((resolve) => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
    await dialog.getByRole("button", { name: "実行する" }).click();
    await expect(dialog).not.toBeVisible();
    await expect(page.getByText("申請が更新されています。再読み込みして確認し直してください", { exact: true })).toBeVisible();
  });

  test("confirmed content edits require a reason and reapproval, and pending deletion is soft", async ({ page }) => {
    const name = uniqueDescription("reapprove purchase");
    const { transactionId, itemId } = await createPurchase(name);
    await approve(transactionId, itemId);
    await openLedger(page, groups.team.name);
    await editMenu(page, name, "編集");
    const dialog = page.getByRole("dialog", { name: "取引の編集" });
    await expect(dialog.getByText("変更すると受付中に戻り、再承認が必要です。", { exact: false })).toBeVisible();
    await dialog.getByLabel("変更理由", { exact: true }).fill("購入内容の記載訂正");
    await dialog.getByLabel("概要", { exact: true }).fill(`${name} corrected`);
    await dialog.getByRole("button", { name: "登録する" }).click();
    await expect(dialog).not.toBeVisible();
    expect((await expectedState(transactionId, itemId)).tx.approval_status).toBe("pending");
    await editMenu(page, `${name} corrected`, "削除");
    await page.getByRole("alertdialog").getByRole("button", { name: "削除", exact: true }).click();
    await expect.poll(async () => (await localAdmin().from("transactions").select("deleted_at").eq("id", transactionId).single()).data?.deleted_at).toBeTruthy();
    expect((await (await actor("memberA")).from("subsidy_item_links").select("id").eq("transaction_id", transactionId)).data).toHaveLength(1);
  });

  test("self-decision is neither offered nor accepted, including privileged users", async ({ page }) => {
    const name = uniqueDescription("accounting own purchase");
    const { transactionId, itemId } = await createPurchase(name, "accounting");
    await openLedger(page, groups.team.name);
    await expect(transactionRow(page, name).getByRole("button", { name: "承認する", exact: true })).toHaveCount(0);
    const state = await expectedState(transactionId, itemId);
    const { error } = await (await actor("accounting")).rpc("decide_linked_purchase", { p_transaction_id: transactionId, p_expected_tx_version: state.tx.version, p_expected_items: [state.item], p_decision: "approve", p_financial_account_id: (await setupMetadata()).financialAccountId, p_receipt_confirmations: [], p_reason: "" });
    expect(error?.message).toBe("subsidy_purchase_self_decision_denied");
  });

  test("reimbursement preserves history and refunded purchases show the consult message", async ({ page }) => {
    const name = uniqueDescription("purchase refund");
    const { transactionId, itemId } = await createPurchase(name);
    await approve(transactionId, itemId);
    await openLedger(page, groups.team.name);
    const row = transactionRow(page, name);
    await row.getByRole("button", { name: "返金済みにする", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "返金済みにする", exact: true });
    await dialog.getByRole("button", { name: "実行する" }).click();
    await expect(dialog).not.toBeVisible();
    await expect(row).toContainText("この変更には会計処理の確認が必要です。現在は実行できません");
    expect((await expectedState(transactionId, itemId)).tx.approval_status).toBe("refunded");
    await expect(row.getByRole("button", { name: "メニューを開く" })).toHaveCount(0);
  });

  test("deleting a confirmed purchase requires a reason and retains its receipt", async ({ page }) => {
    const name = uniqueDescription("confirmed deletion");
    const { transactionId, itemId } = await createPurchase(name);
    await approve(transactionId, itemId);
    await openLedger(page, groups.team.name);
    await editMenu(page, name, "削除");
    const dialog = page.getByRole("alertdialog");
    await expect(dialog.getByRole("button", { name: "削除", exact: true })).toBeDisabled();
    await dialog.getByRole("textbox", { name: "削除理由" }).fill("重複した経費の訂正");
    await dialog.getByRole("button", { name: "削除", exact: true }).click();
    await expect(dialog).not.toBeVisible();
    const { data } = await localAdmin().from("transactions").select("deleted_at, receipt_url").eq("id", transactionId).single();
    expect(data?.deleted_at).toBeTruthy(); expect(data?.receipt_url).toBeTruthy();
  });

  test("a lost create response retains the draft UUID and uploaded receipt for replay", async ({ browser }) => {
    const name = uniqueDescription("uncertain purchase");
    await seedItem(name);
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const page = await context.newPage();
    const requests: string[] = [];
    await page.route("**/subsidies", async (route) => {
      const request = route.request();
      const body = request.postData() ?? "";
      if (request.method() === "POST" && request.headers()["next-action"] && body.includes(name)) {
        requests.push(body);
        if (requests.length === 1) {
          await route.fetch(); // Commit successfully, then lose only the response.
          await route.abort("failed");
          return;
        }
      }
      await route.continue();
    });
    try {
      await page.goto("/subsidies");
      await page.getByRole("region", { name: "支援金の購入登録" }).locator("div.rounded").filter({ hasText: name }).getByRole("button", { name: "購入を記録" }).click();
      const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
      await dialog.getByLabel("金額 (円)", { exact: true }).fill("15000");
      await dialog.getByRole("spinbutton", { name: "内訳金額 1", exact: true }).fill("12000");
      await dialog.locator('input[type="file"]').setInputFiles("e2e/fixtures/receipt.pdf");
      await dialog.getByRole("button", { name: "登録する", exact: true }).click();
      await expect(dialog.getByRole("button", { name: "登録する", exact: true })).toBeEnabled();
      const { data: before } = await localAdmin().from("transactions").select("id, receipt_url").eq("description", `[支援金] ${name}`).single();
      expect(before?.receipt_url).toBeTruthy();
      await dialog.getByRole("button", { name: "登録する", exact: true }).click();
      await expect(dialog).not.toBeVisible();
      const { data: after } = await localAdmin().from("transactions").select("id, receipt_url").eq("description", `[支援金] ${name}`);
      expect(after).toEqual([before]);
      expect(requests).toHaveLength(2);
      expect(requests.every((body) => body.includes(before!.id) && body.includes(before!.receipt_url!))).toBe(true);
      const { error } = await localAdmin().storage.from("receipts").download(before!.receipt_url!);
      expect(error).toBeNull();
    } finally { await context.close(); }
  });

  test("own applications retain approval evidence for legacy confirmed states", async ({ browser }) => {
    const name = uniqueDescription("legacy confirmed own application");
    const { transactionId, itemId } = await createPurchase(name, "admin");
    await approve(transactionId, itemId);
    const { data: stored } = await localAdmin().from("transactions").select("receipt_url").eq("id", transactionId).single();
    const legacyReceipt = `${process.env.NEXT_PUBLIC_SUPABASE_URL}/storage/v1/object/public/receipts/${stored!.receipt_url}`;
    const { error } = await localAdmin().from("transactions").update({ approval_status: "accepted", receipt_url: legacyReceipt }).eq("id", transactionId);
    expect(error).toBeNull();
    const context = await browser.newContext({ storageState: authPath("admin") });
    try {
      const page = await context.newPage();
      await page.goto("/applications");
      await editMenu(page, name, "編集");
      const dialog = page.getByRole("dialog", { name: "取引の編集" });
      await expect(dialog.getByRole("textbox", { name: "変更理由", exact: true })).toBeVisible();
      await expect(dialog.getByText("変更すると受付中に戻り、再承認が必要です。", { exact: false })).toBeVisible();
      await dialog.getByRole("textbox", { name: "変更理由", exact: true }).fill("旧状態の経費内容を訂正");
      await dialog.getByLabel("概要", { exact: true }).fill(`${name} corrected`);
      await dialog.getByRole("button", { name: "登録する", exact: true }).click();
      await expect(dialog).not.toBeVisible();
      expect((await expectedState(transactionId, itemId)).tx.approval_status).toBe("pending");
    } finally { await context.close(); }
  });

  // --- Issue #215 PR B1: links before 審査通過 and applicant links after filing ---
  // Scenarios marked "needs B1 DB" submit a purchase that only the B1 migration
  // (20261216100000) accepts; they run in CI after `supabase db reset`.

  test("applicant sees the pre-approval notice in the checklist and files a receipt linked to it (needs B1 DB)", async ({ browser }) => {
    const itemName = uniqueDescription("pre-approval item");
    const description = uniqueDescription("pre-approval receipt");
    const itemId = await seedItem(itemName, 15000, { status: "accounting_received", approved_amount: null });
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const page = await context.newPage();
    try {
      await page.goto("/applications");
      await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
      const dialog = page.getByRole("dialog", { name: "新規取引の登録" });
      const panel = dialog.getByRole("group", { name: "あなたの支援金申請（この領収書に含まれる品目を選択）" });
      const entry = panel.getByRole("listitem").filter({ hasText: itemName });
      await expect(entry).toContainText("受付済");
      await expect(entry).toContainText("審査前の品目です。支援金が出なかった場合、この購入は部費で負担します");
      await entry.getByRole("checkbox").check();
      await dialog.getByLabel("金額 (円)", { exact: true }).fill("15000");
      await dialog.getByLabel("概要", { exact: true }).fill(description);
      await panel.getByLabel(`内訳金額（${itemName}）`).fill("9000");
      await dialog.locator('input[type="file"]').setInputFiles("e2e/fixtures/receipt.pdf");
      await dialog.getByRole("button", { name: "登録する", exact: true }).click();
      await expect(dialog).not.toBeVisible();

      const { data: tx } = await localAdmin().from("transactions").select("id, approval_status").eq("description", description).single();
      expect(tx?.approval_status).toBe("pending");
      const { data: links } = await (await actor("memberA")).from("subsidy_item_links").select("subsidy_item_id, allocated_amount, role").eq("transaction_id", tx!.id);
      expect(links).toEqual([{ subsidy_item_id: itemId, allocated_amount: 9000, role: "purchase" }]);
      expect((await localAdmin().from("subsidy_items").select("status").eq("id", itemId).single()).data?.status).toBe("accounting_received");
    } finally { await context.close(); }
  });

  async function openRowMenu(page: Page, description: string, width: number): Promise<void> {
    if (width > 1000) {
      await transactionRow(page, description).getByRole("button", { name: "メニューを開く" }).click();
      return;
    }
    const card = page.locator('[data-slot="collapsible"]').filter({ hasText: description });
    await card.getByRole("button", { name: "詳細" }).click();
    await card.getByRole("button", { name: "メニューを開く" }).click();
  }

  for (const viewport of [{ width: 1440, height: 1000 }, { width: 412, height: 915 }]) {
    test(`applicant opens 支援金品目に紐付け for an own pending expense with the group fixed at width ${viewport.width}`, async ({ browser }) => {
      const itemName = uniqueDescription(`row action item ${viewport.width}`);
      const otherGroupName = uniqueDescription(`row action other group ${viewport.width}`);
      const description = uniqueDescription(`row action expense ${viewport.width}`);
      await seedItem(itemName, 15000, { status: "accounting_received", approved_amount: null });
      await seedItem(otherGroupName, 15000, { accounting_group_id: groups.open.id });
      const txId = await seedExpense("memberA", description, groups.team.id, -5000);
      const metadata = await setupMetadata();
      const { error } = await localAdmin().from("transactions").update({ receipt_url: `${metadata.userIds.memberA}/${randomUUID()}.pdf` }).eq("id", txId);
      expect(error).toBeNull();
      const context = await browser.newContext({ storageState: authPath("memberA"), viewport });
      const page = await context.newPage();
      try {
        await page.goto("/applications");
        await openRowMenu(page, description, viewport.width);
        await page.getByRole("menuitem", { name: /支援金品目に紐付け/ }).click();
        const dialog = page.getByRole("dialog", { name: "支援金品目に紐付け" });
        await expect(dialog).toBeVisible();
        const entry = (name: string) => dialog.getByRole("listitem").filter({ hasText: name });
        await expect(entry(itemName).getByRole("checkbox")).toBeEnabled();
        await expect(entry(itemName)).toContainText("審査前の品目です");
        // The group is the expense's own and cannot be switched here.
        await expect(entry(otherGroupName).getByRole("checkbox")).toBeDisabled();
        await expect(entry(otherGroupName)).toContainText("会計グループが違うため別の経費申請に分けてください");
        await expect(dialog.getByRole("button", { name: "紐付ける", exact: true })).toBeDisabled();
        await entry(itemName).getByRole("checkbox").check();
        await dialog.getByLabel(`内訳金額（${itemName}）`).fill("3000");
        await expect(dialog.getByText("支援金対象外の経費:", { exact: false })).toContainText("2,000");
        await expect(dialog.getByRole("button", { name: "紐付ける", exact: true })).toBeEnabled();
        await dialog.getByRole("button", { name: "キャンセル" }).click();
        await expect(dialog).not.toBeVisible();
        expect((await (await actor("memberA")).from("subsidy_item_links").select("id").eq("transaction_id", txId)).data).toHaveLength(0);
      } finally { await context.close(); }
    });
  }

  test("the row action is disabled without a receipt and absent for approved or linked expenses", async ({ browser }) => {
    const noReceipt = uniqueDescription("row action no receipt");
    const approved = uniqueDescription("row action approved");
    const linked = uniqueDescription("row action linked");
    await seedExpense("memberA", noReceipt);
    const approvedId = await seedExpense("memberA", approved);
    const metadata = await setupMetadata();
    const { error } = await localAdmin().from("transactions").update({
      receipt_url: `${metadata.userIds.memberA}/${randomUUID()}.pdf`, approval_status: "approved",
      approved_by: metadata.userIds.accounting, approved_at: new Date().toISOString(),
    }).eq("id", approvedId);
    expect(error).toBeNull();
    await createPurchase(linked);
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const page = await context.newPage();
    try {
      await page.goto("/applications");
      await transactionRow(page, noReceipt).getByRole("button", { name: "メニューを開く" }).click();
      const action = page.getByRole("menuitem", { name: /支援金品目に紐付け/ });
      await expect(action).toHaveAttribute("aria-disabled", "true");
      await expect(action).toContainText("領収書を添付してから紐付けてください");
      await page.keyboard.press("Escape");
      await transactionRow(page, linked).getByRole("button", { name: "メニューを開く" }).click();
      await expect(page.getByRole("menuitem", { name: /支援金品目に紐付け/ })).toHaveCount(0);
      await page.keyboard.press("Escape");
      // An approved own expense has no actions at all for a member.
      await expect(transactionRow(page, approved).getByRole("button", { name: "メニューを開く" })).toHaveCount(0);
    } finally { await context.close(); }
  });

  test("applicant links an own pending expense to a pre-approval item afterwards, and 会計 sees the notice when approving (needs B1 DB)", async ({ browser, page }) => {
    const itemName = uniqueDescription("link later item");
    const description = uniqueDescription("link later expense");
    const itemId = await seedItem(itemName, 15000, { status: "application_in_progress", approved_amount: null });
    const txId = await seedExpense("memberA", description, groups.team.id, -5000);
    const metadata = await setupMetadata();
    const { error } = await localAdmin().from("transactions").update({ receipt_url: `${metadata.userIds.memberA}/${randomUUID()}.pdf` }).eq("id", txId);
    expect(error).toBeNull();
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const memberPage = await context.newPage();
    try {
      await memberPage.goto("/applications");
      await transactionRow(memberPage, description).getByRole("button", { name: "メニューを開く" }).click();
      await memberPage.getByRole("menuitem", { name: /支援金品目に紐付け/ }).click();
      const dialog = memberPage.getByRole("dialog", { name: "支援金品目に紐付け" });
      const entry = dialog.getByRole("listitem").filter({ hasText: itemName });
      await expect(entry).toContainText("審査前の品目です");
      await entry.getByRole("checkbox").check();
      await dialog.getByLabel(`内訳金額（${itemName}）`).fill("3000");
      await dialog.getByRole("button", { name: "紐付ける", exact: true }).click();
      await expect(dialog).not.toBeVisible();
      await expect(transactionRow(memberPage, description)).toContainText(`支援金: ${itemName}`);
      const { data: links } = await (await actor("memberA")).from("subsidy_item_links").select("subsidy_item_id, allocated_amount, role").eq("transaction_id", txId);
      expect(links).toEqual([{ subsidy_item_id: itemId, allocated_amount: 3000, role: "purchase" }]);
      expect((await localAdmin().from("transactions").select("approval_status").eq("id", txId).single()).data?.approval_status).toBe("pending");
      // A second link attempt is not offered: the expense already has a purchase link.
      await memberPage.reload();
      await transactionRow(memberPage, description).getByRole("button", { name: "メニューを開く" }).click();
      await expect(memberPage.getByRole("menuitem", { name: /支援金品目に紐付け/ })).toHaveCount(0);
    } finally { await context.close(); }

    await openLedger(page, groups.team.name);
    await transactionRow(page, description).getByRole("button", { name: "承認する", exact: true }).click();
    const approval = page.getByRole("dialog", { name: "支援金の購入を承認" });
    await expect(approval).toContainText("審査前の支援金品目を含みます。支援金が出なかった場合、この購入は部費で負担します");
    await expect(approval).toContainText(`${itemName}（申請中）`);
  });

  test("会計 sends a linked 受付済 item to 却下 and the purchase is badged as excluded", async ({ page }) => {
    const name = uniqueDescription("reject linked item");
    const { transactionId, itemId } = await createPurchase(name);
    // createPurchase links an approved item; the pre-approval state is set directly (service role) for the status flow.
    const { error } = await localAdmin().from("subsidy_items").update({ status: "accounting_received", approved_amount: null }).eq("id", itemId);
    expect(error).toBeNull();
    await page.goto("/subsidies/manage");
    const row = page.getByRole("row").filter({ hasText: name });
    await row.getByRole("combobox").click();
    await page.getByRole("option", { name: "却下", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: `「${name}」の状況を変更` });
    await dialog.getByLabel("変更理由", { exact: false }).fill("支援課へ申請できない品目のため");
    await dialog.getByRole("button", { name: "変更内容を確認" }).click();
    await expect(dialog).toContainText("紐付いた購入は残り、部費の負担になります");
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(dialog).not.toBeVisible();
    expect((await localAdmin().from("subsidy_items").select("status").eq("id", itemId).single()).data?.status).toBe("rejected");
    expect((await (await actor("accounting")).from("subsidy_item_links").select("id").eq("transaction_id", transactionId)).data).toHaveLength(1);
    await openLedger(page, groups.team.name);
    await expect(transactionRow(page, name)).toContainText("支援金対象外（却下）", { timeout: 20_000 });
  });

  // --- Issue #215 PR B2: remove every subsidy link ---
  // Scenarios marked "needs B2 DB" call unlink_subsidy_purchase (migration
  // 20261217100000); they run in CI after `supabase db reset`. The others only
  // exercise the row menu and the confirmation dialog.

  test("the unlink confirmation explains the effect and, for an approved purchase, gates on a reason and a confirmation", async ({ browser, page }) => {
    const name = uniqueDescription("unlink dialog");
    const { transactionId, itemId } = await createPurchase(name);
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const memberPage = await context.newPage();
    try {
      await memberPage.goto("/applications");
      await transactionRow(memberPage, name).getByRole("button", { name: "メニューを開く" }).click();
      await memberPage.getByRole("menuitem", { name: /支援金の紐付けを外す/ }).click();
      const dialog = memberPage.getByRole("dialog", { name: "支援金の紐付けをすべて外しますか" });
      await expect(dialog).toContainText("経費申請は通常の経費（部費で負担）として残ります");
      await expect(dialog.getByRole("list", { name: "外す紐付け" })).toContainText(name);
      await expect(dialog.getByLabel("理由")).toHaveCount(0);
      await expect(dialog.getByRole("button", { name: "紐付けを外す", exact: true })).toBeEnabled();
      await dialog.getByRole("button", { name: "キャンセル" }).click();
      await expect(dialog).not.toBeVisible();
    } finally { await context.close(); }
    expect((await expectedState(transactionId, itemId)).tx.approval_status).toBe("pending");

    await approve(transactionId, itemId);
    await openLedger(page, groups.team.name);
    await transactionRow(page, name).getByRole("button", { name: "メニューを開く" }).click();
    await page.getByRole("menuitem", { name: /支援金の紐付けを外す/ }).click();
    const approvedDialog = page.getByRole("dialog", { name: "支援金の紐付けをすべて外しますか" });
    const submit = approvedDialog.getByRole("button", { name: "紐付けを外す", exact: true });
    await expect(approvedDialog).toContainText("承認はそのまま保持され");
    await expect(submit).toBeDisabled();
    await approvedDialog.getByLabel("理由").fill("申請を取り下げたため");
    await expect(submit).toBeDisabled();
    await approvedDialog.getByRole("checkbox", { name: /承認された経費申請から紐付けを外すことを確認しました/ }).check();
    await expect(submit).toBeEnabled();
    await approvedDialog.getByRole("button", { name: "キャンセル" }).click();
    await expect(approvedDialog).not.toBeVisible();
    expect(await purchaseLinkCount(transactionId)).toBe(1);
    // A member cannot unlink an approved purchase: no menu at all.
    const memberContext = await browser.newContext({ storageState: authPath("memberA") });
    try {
      const memberPage = await memberContext.newPage();
      await memberPage.goto("/applications");
      await expect(transactionRow(memberPage, name).getByRole("button", { name: "メニューを開く" })).toHaveCount(0);
    } finally { await memberContext.close(); }
  });

  test("applicant unlinks an own pending 経費申請 and it becomes an ordinary editable expense (needs B2 DB)", async ({ browser }) => {
    const name = uniqueDescription("unlink own pending");
    const { transactionId, itemId } = await createPurchase(name);
    const before = await localAdmin().from("transactions").select("amount, receipt_url, approval_status, financial_account_id").eq("id", transactionId).single();
    expect(before.error).toBeNull();
    const context = await browser.newContext({ storageState: authPath("memberA") });
    const page = await context.newPage();
    try {
      await page.goto("/applications");
      await expect(transactionRow(page, name)).toContainText(`支援金: ${name}`);
      await transactionRow(page, name).getByRole("button", { name: "メニューを開く" }).click();
      await page.getByRole("menuitem", { name: /支援金の紐付けを外す/ }).click();
      const dialog = page.getByRole("dialog", { name: "支援金の紐付けをすべて外しますか" });
      await dialog.getByRole("button", { name: "紐付けを外す", exact: true }).click();
      await expect(dialog).not.toBeVisible();
      await expect(transactionRow(page, name)).not.toContainText(`支援金: ${name}`);

      expect(await purchaseLinkCount(transactionId)).toBe(0);
      const after = await localAdmin().from("transactions").select("amount, receipt_url, approval_status, financial_account_id").eq("id", transactionId).single();
      expect(after.data).toEqual(before.data);
      expect((await localAdmin().from("subsidy_items").select("status").eq("id", itemId).single()).data?.status).toBe("approved");
      // The unlinked expense offers the ordinary edit and no longer the unlink.
      await transactionRow(page, name).getByRole("button", { name: "メニューを開く" }).click();
      await expect(page.getByRole("menuitem", { name: "編集", exact: true })).toBeVisible();
      await expect(page.getByRole("menuitem", { name: /支援金の紐付けを外す/ })).toHaveCount(0);
    } finally { await context.close(); }
  });

  test("会計 unlinks an approved 経費申請 with a reason and the approval is kept (needs B2 DB)", async ({ page }) => {
    const name = uniqueDescription("unlink approved");
    const { transactionId, itemId } = await createPurchase(name);
    await approve(transactionId, itemId);
    const before = await localAdmin().from("transactions").select("amount, approval_status, approved_by, approved_at, financial_account_id").eq("id", transactionId).single();
    expect(before.data?.approval_status).toBe("approved");
    await openLedger(page, groups.team.name);
    await transactionRow(page, name).getByRole("button", { name: "メニューを開く" }).click();
    await page.getByRole("menuitem", { name: /支援金の紐付けを外す/ }).click();
    const dialog = page.getByRole("dialog", { name: "支援金の紐付けをすべて外しますか" });
    await dialog.getByLabel("理由").fill("申請を取り下げたため");
    await dialog.getByRole("checkbox", { name: /承認された経費申請から紐付けを外すことを確認しました/ }).check();
    await dialog.getByRole("button", { name: "紐付けを外す", exact: true }).click();
    await expect(dialog).not.toBeVisible();
    await expect(transactionRow(page, name)).not.toContainText(`支援金: ${name}`, { timeout: 20_000 });

    expect(await purchaseLinkCount(transactionId)).toBe(0);
    const after = await localAdmin().from("transactions").select("amount, approval_status, approved_by, approved_at, financial_account_id").eq("id", transactionId).single();
    expect(after.data).toEqual(before.data);
    const { data: audit } = await localAdmin().from("audit_logs").select("new_data").eq("record_id", transactionId).eq("source", "db_rpc");
    const rpc = audit?.map((row) => (row.new_data as { _rpc?: Record<string, unknown> })._rpc).find((entry) => entry?.name === "unlink_subsidy_purchase");
    expect(rpc).toMatchObject({ approval_preserved: true, actor_scope: "manager", reason: "申請を取り下げたため" });
  });

  test("flag-off keeps legacy creation and existing purchase maintenance", async ({ page }) => {
    const name = uniqueDescription("flag-off maintenance");
    await createPurchase(name);
    await flag(false);
    try {
      await page.goto("/applications");
      await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
      const dialog = page.getByRole("dialog");
      await dialog.getByRole("combobox", { name: "会計グループ", exact: true }).click();
      await page.getByRole("option", { name: groups.team.name, exact: true }).click();
      await expect(dialog.getByRole("group", { name: "支援金品目への内訳" })).toHaveCount(0);
      await page.goto("/subsidies/manage");
      await expect(page.getByRole("button", { name: /既存の経費申請を紐付け/ })).toHaveCount(0);
      await openLedger(page, groups.team.name);
      await expect(transactionRow(page, name)).toContainText(`支援金: ${name}`);
    } finally { await flag(true); }
  });
});
