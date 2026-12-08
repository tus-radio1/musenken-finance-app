import { test, expect, type Locator, type Page, type Request } from "@playwright/test";
import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createServerClient } from "@supabase/ssr";
import type { Database } from "../lib/database.types";
import { authPath, localAdmin, groups, setupMetadata, uniqueDescription, openLedger, transactionRow, seedSubsidyItem, type UserRole } from "./support";

// PR6b: linked status lifecycle, filing lock and admin correction. Linked
// fixtures need the flag only while purchases are created; the suite restores
// 'false' afterwards, as subsidy-purchase.spec.ts does.

async function flag(enabled: boolean): Promise<void> {
  const { error } = await localAdmin().from("system_config").update({ value: String(enabled) }).eq("key", "subsidy_linked_ledger_enabled");
  if (error) throw error;
}
async function actor(role: UserRole) {
  localAdmin();
  const state = JSON.parse(await readFile(authPath(role), "utf8")) as { cookies: { name: string; value: string }[] };
  return createServerClient<Database>(process.env.NEXT_PUBLIC_SUPABASE_URL!, process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY!, {
    cookies: { getAll: () => state.cookies, setAll: () => {} },
  });
}
async function seedLinkedItem(name: string, applicant: UserRole = "memberA"): Promise<string> {
  const metadata = await setupMetadata();
  const id = randomUUID();
  const { error } = await localAdmin().from("subsidy_items").insert({
    id, category: "activity", term: 1, expense_type: "equipment", name, requested_amount: 15000, approved_amount: 10000,
    applicant_id: metadata.userIds[applicant], accounting_group_id: groups.team.id, fiscal_year_id: metadata.fiscalYear,
    status: "approved", ledger_mode: "linked", filing_locked: false, justification: "PR6 local E2E",
  });
  if (error) throw error;
  return id;
}
/** A 15,000 yen receipt allocating 12,000 to a 15,000 request: a partial purchase. */
async function createPurchase(name: string, owner: UserRole = "memberA") {
  const metadata = await setupMetadata();
  const itemId = await seedLinkedItem(name, owner);
  const receiptPath = `${metadata.userIds[owner]}/${randomUUID()}.pdf`;
  const { error: uploadError } = await localAdmin().storage.from("receipts").upload(receiptPath, await readFile("e2e/fixtures/receipt.pdf"), { contentType: "application/pdf" });
  if (uploadError) throw uploadError;
  const { data: item, error } = await localAdmin().from("subsidy_items").select("id, status, version").eq("id", itemId).single();
  if (error || !item) throw error;
  const transactionId = randomUUID();
  const { error: rpcError } = await (await actor(owner)).rpc("record_subsidy_purchase", {
    p_transaction_id: transactionId,
    p_purchase: { date: metadata.date, amount: 15000, accounting_group_id: groups.team.id, description: name, receipt_url: receiptPath, remarks: null },
    p_allocations: [{ subsidy_item_id: itemId, allocated_amount: 12000 }], p_expected_items: [item],
  });
  if (rpcError) throw rpcError;
  return { transactionId, itemId };
}
async function state(transactionId: string, itemId: string) {
  const admin = localAdmin();
  const [{ data: tx, error: txError }, { data: item, error: itemError }] = await Promise.all([
    admin.from("transactions").select("id, version, approval_status, amount").eq("id", transactionId).single(),
    admin.from("subsidy_items").select("id, version, status, filing_locked, remarks").eq("id", itemId).single(),
  ]);
  if (!tx || !item || txError || itemError) throw txError ?? itemError;
  return { tx, item };
}
async function rpcAudits(recordId: string): Promise<number> {
  const { count, error } = await localAdmin().from("audit_logs").select("id", { count: "exact", head: true })
    .eq("record_id", recordId).eq("source", "db_rpc");
  if (error) throw error;
  return count ?? 0;
}
/** Item ids and allocations of a purchase, read as the admin through RLS. */
async function purchaseLinks(transactionId: string) {
  const { data, error } = await (await actor("admin")).from("subsidy_item_links")
    .select("subsidy_item_id, allocated_amount").eq("transaction_id", transactionId).order("subsidy_item_id");
  if (error) throw error;
  return data;
}
/**
 * Two clicks in one task (React has not re-rendered the disabled state in
 * between), then waits for `done`. Returns how many server-action POSTs
 * whose arguments contain `marker` the page sent meanwhile (the refresh after
 * success may call other actions); a guarded dialog sends exactly one.
 */
async function clickTwiceInOneFrame(page: Page, button: Locator, marker: string, done: () => Promise<void>): Promise<number> {
  await expect(button).toBeEnabled();
  let actions = 0;
  const count = (request: Request) => {
    if (request.method() === "POST" && request.headers()["next-action"] && (request.postData() ?? "").includes(marker)) actions += 1;
  };
  page.on("request", count);
  try {
    await button.evaluate((element: HTMLElement) => { element.click(); element.click(); });
    await done();
  } finally {
    page.off("request", count);
  }
  return actions;
}
async function decide(transactionId: string, itemId: string, decision: "approve" | "refund"): Promise<void> {
  const current = await state(transactionId, itemId);
  const { error } = await (await actor("accounting")).rpc("decide_linked_purchase", {
    p_transaction_id: transactionId, p_expected_tx_version: current.tx.version, p_decision: decision,
    // The generated Args type marks the wallet as text; refunds send SQL NULL.
    p_financial_account_id: (decision === "approve" ? (await setupMetadata()).financialAccountId : null) as string,
    p_expected_items: [{ id: current.item.id, status: current.item.status, version: current.item.version }],
    p_receipt_confirmations: [], p_reason: "",
  });
  if (error) throw error;
}
function escapeRegExp(value: string): string {
  return value.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
}
async function openStatusDialog(page: Page, name: string, target: string) {
  const row = page.getByRole("row").filter({ hasText: name }).first();
  await row.getByRole("combobox").click();
  await page.getByRole("option", { name: target, exact: true }).click();
  return page.getByRole("dialog", { name: new RegExp(escapeRegExp(name)) });
}

test.describe("linked subsidy lifecycle (PR6)", () => {
  test.use({ storageState: authPath("accounting") });
  test.beforeAll(async () => { await flag(true); });
  test.afterAll(async () => {
    await flag(false);
    const { data, error } = await localAdmin().from("system_config").select("value").eq("key", "subsidy_linked_ledger_enabled").single();
    expect(error).toBeNull(); expect(data?.value).toBe("false");
  });

  test("receipt check needs the partial acknowledgement; filing locks the item and S → V keeps the lock", async ({ page }) => {
    const name = uniqueDescription("linked filing");
    const { transactionId, itemId } = await createPurchase(name);
    await decide(transactionId, itemId, "approve");
    await page.goto("/subsidies/manage");
    const row = page.getByRole("row").filter({ hasText: name }).first();
    await expect(row).toBeVisible();
    await expect(row).not.toContainText("PR2では状況変更できません");

    // V -> C: the partial purchase must be acknowledged, and the checkbox invalidates the preview.
    let dialog = await openStatusDialog(page, name, "領収書受領済");
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("一部購入であることを確認してください", { exact: true })).toBeVisible();
    await expect(dialog.getByText("確認済み購入額", { exact: true })).toBeVisible();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await dialog.getByRole("checkbox", { name: "購入合計が申請額より少ない一部購入であることを確認しました" }).check();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("確認結果: 変更可能", { exact: true })).toBeVisible();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(dialog).toBeHidden();
    await expect.poll(async () => (await state(transactionId, itemId)).item.status).toBe("receipt_received");
    // Wait for the refreshed row so the next preview carries the new version.
    await expect(row).toContainText("領収書受領済");

    // C -> S: filing needs an explicit confirmation and records a snapshot.
    dialog = await openStatusDialog(page, name, "領収書提出済");
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("提出すると、この品目の購入内容は変更できなくなります", { exact: true })).toBeVisible();
    await expect(dialog.getByRole("button", { name: "変更する", exact: true })).toBeDisabled();
    await dialog.getByRole("checkbox", { name: "提出後は、この品目の購入内容を変更できなくなることを確認しました" }).check();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(dialog).toBeHidden();
    await expect(row).toContainText("提出済（ロック）");
    expect((await state(transactionId, itemId)).item).toMatchObject({ status: "receipt_submitted", filing_locked: true });
    const { data: filings } = await localAdmin().from("subsidy_item_filings").select("filing_no, receipt_paths").eq("subsidy_item_id", itemId);
    expect(filings).toHaveLength(1);
    expect(filings?.[0].receipt_paths).toHaveLength(1);

    // 会計 reads the filing history in the item detail.
    await row.getByRole("button", { name: `詳細（${name}）`, exact: true }).click();
    const detail = page.getByLabel(`${name}の購入と提出記録`);
    await expect(detail.getByText("支援課への提出記録", { exact: true })).toBeVisible();
    await expect(detail).toContainText("第1回");

    // The filed item accepts only 備考.
    await row.getByRole("button", { name: "編集", exact: true }).click();
    const edit = page.getByRole("dialog", { name: "申請情報の編集" });
    await expect(edit.getByText("支援課へ提出済みのため、備考以外は変更・削除できません。", { exact: false })).toBeVisible();
    await expect(edit.getByRole("button", { name: "削除", exact: true })).toHaveCount(0);
    await expect(edit.getByLabel("申請額", { exact: true })).toHaveCount(0);
    await edit.getByLabel("備考", { exact: true }).fill("支援課へ提出済み");
    await edit.getByRole("button", { name: "保存", exact: true }).click();
    await expect(edit).toBeHidden();
    await expect.poll(async () => (await state(transactionId, itemId)).item.remarks).toBe("支援課へ提出済み");

    // S -> V is a warning, needs a reason and keeps the lock.
    await page.reload();
    dialog = await openStatusDialog(page, name, "審査通過");
    await dialog.getByLabel("変更理由").fill("支援課から差し戻しの連絡があったため");
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("確認結果: 確認が必要", { exact: true })).toBeVisible();
    await expect(dialog.getByText("支援課へ提出済みのため、状況を戻しても購入内容の変更ロックは解除されません。", { exact: true })).toBeVisible();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(dialog).toBeHidden();
    await expect.poll(async () => (await state(transactionId, itemId)).item.status).toBe("approved");
    expect((await state(transactionId, itemId)).item.filing_locked).toBe(true);

    // Purchases of a filed item stay frozen after moving back (Q1 = A).
    const current = await state(transactionId, itemId);
    const { error } = await (await actor("accounting")).rpc("update_linked_purchase", {
      p_transaction_id: transactionId, p_expected_tx_version: current.tx.version,
      p_expected_items: [{ id: itemId, status: current.item.status, version: current.item.version }],
      p_changes: { description: `${name} changed` }, p_allocations: null, p_reason: "訂正",
    });
    expect(error?.message).toBe("subsidy_purchase_locked");
  });

  test("linked 未執行 keeps the purchase as a group expense with unchanged budget totals", async ({ page }) => {
    const name = uniqueDescription("linked unexecuted");
    const { transactionId, itemId } = await createPurchase(name);
    await decide(transactionId, itemId, "approve");
    const metadata = await setupMetadata();
    const usage = async () => {
      const { data, error } = await (await actor("accounting")).rpc("get_budget_usage", { p_fiscal_year_id: metadata.fiscalYear });
      if (error) throw error;
      return data.find((row) => row.accounting_group_id === groups.team.id);
    };
    const before = await usage();
    const txBefore = (await state(transactionId, itemId)).tx;

    await page.goto("/subsidies/manage");
    const dialog = await openStatusDialog(page, name, "未執行");
    await dialog.getByLabel("変更理由").fill("購入品を支援金の対象外にするため");
    await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
    await expect(dialog.getByText("購入は班の支出として残ります", { exact: false }).first()).toBeVisible();
    await dialog.getByRole("button", { name: "変更する", exact: true }).click();
    await expect(dialog).toBeHidden();
    await expect.poll(async () => (await state(transactionId, itemId)).item.status).toBe("unexecuted");

    const after = await state(transactionId, itemId);
    expect(after.tx).toEqual(txBefore);
    expect(await usage()).toEqual(before);
    await openLedger(page, groups.team.name);
    await expect(transactionRow(page, name)).toContainText("支援金対象外（未執行）");
  });

  test("admin unlinks a refunded purchase with a self-correction warning; 会計 sees no correction", async ({ page, browser }) => {
    const name = uniqueDescription("linked correction");
    const { transactionId, itemId } = await createPurchase(name, "admin");
    await decide(transactionId, itemId, "approve");
    await decide(transactionId, itemId, "refund");
    // Another approved item of the group, so the flag decides whether additions are offered.
    await seedLinkedItem(uniqueDescription("correction candidate"));

    await openLedger(page, groups.team.name);
    await expect(transactionRow(page, name)).toBeVisible();
    await expect(transactionRow(page, name).getByRole("button", { name: "紐付けを訂正" })).toHaveCount(0);

    const context = await browser.newContext({ storageState: authPath("admin") });
    try {
      const adminPage = await context.newPage();
      await openLedger(adminPage, groups.team.name);
      const row = transactionRow(adminPage, name);
      await row.getByRole("button", { name: "紐付けを訂正", exact: true }).click();
      let dialog = adminPage.getByRole("dialog", { name: "返金済み購入の紐付けを訂正" });
      await expect(dialog.getByLabel("追加する品目")).toBeVisible();
      await dialog.getByRole("button", { name: `外す（${name}）`, exact: true }).click();
      await expect(dialog.getByText("すべての紐付けを外します。", { exact: false })).toBeVisible();
      await dialog.getByLabel("訂正理由（必須）").fill("誤って紐付けた購入のため");
      await dialog.getByRole("button", { name: "訂正内容を確認", exact: true }).click();
      await expect(dialog.getByText("自分が関係する訂正", { exact: false })).toBeVisible();
      await expect(dialog.getByText("この品目の確認済みの購入がなくなります", { exact: true })).toBeVisible();
      await expect(dialog.getByRole("button", { name: "訂正する", exact: true })).toBeDisabled();
      // Changing the reason invalidates the preview.
      await dialog.getByLabel("訂正理由（必須）").fill("誤って紐付けた購入のため（再確認）");
      await expect(dialog.getByText("自分が関係する訂正", { exact: false })).toHaveCount(0);

      // Flag off: removal still works, additions are not offered.
      await flag(false);
      try {
        await adminPage.keyboard.press("Escape");
        await expect(dialog).toBeHidden();
        await row.getByRole("button", { name: "紐付けを訂正", exact: true }).click();
        dialog = adminPage.getByRole("dialog", { name: "返金済み購入の紐付けを訂正" });
        await dialog.getByRole("button", { name: `外す（${name}）`, exact: true }).click();
        await dialog.getByLabel("訂正理由（必須）").fill("誤って紐付けた購入のため");
        await dialog.getByRole("button", { name: "訂正内容を確認", exact: true }).click();
        await expect(dialog.getByText("自分が関係する訂正", { exact: false })).toBeVisible();
        await expect(dialog.getByLabel("追加する品目")).toHaveCount(0);
        await dialog.getByRole("checkbox", { name: "訂正内容を確認しました（理由とともに監査ログに記録されます）" }).check();
        await dialog.getByRole("button", { name: "訂正する", exact: true }).click();
        await expect(dialog).toBeHidden();
      } finally { await flag(true); }

      // service_role has no grant on links; read them as the admin through RLS.
      const { data: links, error: linkError } = await (await actor("admin")).from("subsidy_item_links").select("id").eq("transaction_id", transactionId);
      expect(linkError).toBeNull();
      expect(links).toEqual([]);
      const { tx } = await state(transactionId, itemId);
      expect(tx).toMatchObject({ approval_status: "refunded", amount: -15000 });
      const { data: audit } = await localAdmin().from("audit_logs").select("new_data").eq("record_id", transactionId)
        .eq("source", "db_rpc").order("changed_at", { ascending: false }).limit(1);
      expect(audit?.[0]?.new_data).toMatchObject({ _rpc: { name: "correct_linked_purchase_allocation", self_involved: true, correction: true } });
    } finally { await context.close(); }
  });

  test("status dialog: the filing confirmation resets on every preview, inputs invalidate it, a double click files once", async ({ page }) => {
    const name = uniqueDescription("linked filing dialog");
    const { transactionId, itemId } = await createPurchase(name);
    await decide(transactionId, itemId, "approve");
    const before = await state(transactionId, itemId);
    const { error } = await (await actor("accounting")).rpc("set_subsidy_status", {
      p_id: itemId, p_expected_from: before.item.status, p_expected_version: before.item.version,
      p_to: "receipt_received", p_dry_run: false, p_partial_purchase_confirmed: true,
    });
    expect(error).toBeNull();

    await page.goto("/subsidies/manage");
    const row = page.getByRole("row").filter({ hasText: name }).first();
    await expect(row).toContainText("領収書受領済");
    const dialog = await openStatusDialog(page, name, "領収書提出済");
    const preview = dialog.getByRole("button", { name: "変更内容を確認", exact: true });
    const execute = dialog.getByRole("button", { name: "変更する", exact: true });
    const filingCheckbox = dialog.getByRole("checkbox", { name: "提出後は、この品目の購入内容を変更できなくなることを確認しました" });

    await preview.click();
    await filingCheckbox.check();
    await expect(execute).toBeEnabled();
    // A new preview needs a new confirmation.
    await preview.click();
    await expect(filingCheckbox).not.toBeChecked();
    await expect(execute).toBeDisabled();
    // Changing an input drops the preview and its confirmation.
    await filingCheckbox.check();
    await dialog.getByLabel("変更理由").fill("支援課へ提出");
    await expect(filingCheckbox).toHaveCount(0);
    await expect(execute).toBeDisabled();

    await preview.click();
    await filingCheckbox.check();
    const itemBefore = (await state(transactionId, itemId)).item;
    const auditsBefore = await rpcAudits(itemId);
    expect(await clickTwiceInOneFrame(page, execute, "expectedVersion", () => expect(dialog).toBeHidden())).toBe(1);
    await expect(row).toContainText("提出済（ロック）");
    expect((await state(transactionId, itemId)).item).toMatchObject({
      status: "receipt_submitted", filing_locked: true, version: itemBefore.version + 1,
    });
    expect(await rpcAudits(itemId)).toBe(auditsBefore + 1);
    const { data: filings } = await localAdmin().from("subsidy_item_filings").select("filing_no").eq("subsidy_item_id", itemId);
    expect(filings).toEqual([{ filing_no: 1 }]);
  });

  test("correction dialog: an added item re-allocates, a double click corrects once, a conflict closes and refreshes", async ({ browser }) => {
    const name = uniqueDescription("correction add");
    const { transactionId, itemId } = await createPurchase(name);
    await decide(transactionId, itemId, "approve");
    await decide(transactionId, itemId, "refund");
    const candidateName = uniqueDescription("correction target");
    const candidateId = await seedLinkedItem(candidateName);

    const conflictName = uniqueDescription("correction conflict");
    const conflict = await createPurchase(conflictName);
    await decide(conflict.transactionId, conflict.itemId, "approve");
    await decide(conflict.transactionId, conflict.itemId, "refund");

    const context = await browser.newContext({ storageState: authPath("admin") });
    try {
      const adminPage = await context.newPage();
      await openLedger(adminPage, groups.team.name);

      // Add-item flow: move the allocation from the original item to a candidate.
      const row = transactionRow(adminPage, name);
      await row.getByRole("button", { name: "紐付けを訂正", exact: true }).click();
      const dialog = adminPage.getByRole("dialog", { name: "返金済み購入の紐付けを訂正" });
      await dialog.getByLabel("追加する品目").selectOption({ label: candidateName });
      await dialog.getByRole("button", { name: "品目を追加", exact: true }).click();
      await dialog.getByLabel(`配分額（${candidateName}）`, { exact: true }).fill("5000");
      await dialog.getByRole("button", { name: `外す（${name}）`, exact: true }).click();
      await dialog.getByLabel("訂正理由（必須）").fill("別の品目の購入だったため");
      await dialog.getByRole("button", { name: "訂正内容を確認", exact: true }).click();
      await expect(dialog.getByText("この品目の確認済みの購入がなくなります", { exact: true })).toBeVisible();
      await expect(dialog.getByText(`${candidateName}（審査通過）`, { exact: false })).toBeVisible();
      await dialog.getByRole("checkbox", { name: "訂正内容を確認しました（理由とともに監査ログに記録されます）" }).check();
      const txBefore = (await state(transactionId, itemId)).tx;
      const auditsBefore = await rpcAudits(transactionId);
      expect(await clickTwiceInOneFrame(adminPage, dialog.getByRole("button", { name: "訂正する", exact: true }),
        "expected_tx_version", () => expect(dialog).toBeHidden())).toBe(1);
      await expect(adminPage.getByText("紐付けを訂正しました", { exact: true })).toBeVisible();
      await expect(adminPage.getByText("購入内容が更新されています", { exact: false })).toHaveCount(0);
      expect(await purchaseLinks(transactionId)).toEqual([{ subsidy_item_id: candidateId, allocated_amount: 5000 }]);
      expect((await state(transactionId, itemId)).tx).toMatchObject({ version: txBefore.version + 1, approval_status: "refunded", amount: -15000 });
      expect(await rpcAudits(transactionId)).toBe(auditsBefore + 1);

      // Conflict: the purchase changes after the preview; execution closes the dialog and refreshes.
      const conflictRow = transactionRow(adminPage, conflictName);
      await conflictRow.getByRole("button", { name: "紐付けを訂正", exact: true }).click();
      await dialog.getByRole("button", { name: `外す（${conflictName}）`, exact: true }).click();
      await dialog.getByLabel("訂正理由（必須）").fill("誤って紐付けた購入のため");
      await dialog.getByRole("button", { name: "訂正内容を確認", exact: true }).click();
      await dialog.getByRole("checkbox", { name: "訂正内容を確認しました（理由とともに監査ログに記録されます）" }).check();
      const current = await state(conflict.transactionId, conflict.itemId);
      const { error } = await (await actor("admin")).rpc("correct_linked_purchase_allocation", {
        p_transaction_id: conflict.transactionId, p_expected_tx_version: current.tx.version,
        p_allocations: [{ subsidy_item_id: conflict.itemId, allocated_amount: 11000 }],
        p_expected_items: [{ id: conflict.itemId, status: current.item.status, version: current.item.version }],
        p_reason: "別の管理者による訂正", p_dry_run: false,
      });
      expect(error).toBeNull();
      await dialog.getByRole("button", { name: "訂正する", exact: true }).click();
      await expect(dialog).toBeHidden();
      await expect(adminPage.getByText("購入内容が更新されています。再読み込みして確認し直してください", { exact: true })).toBeVisible();
      expect(await purchaseLinks(conflict.transactionId)).toEqual([{ subsidy_item_id: conflict.itemId, allocated_amount: 11000 }]);
    } finally { await context.close(); }
  });

  test("flag-off parity: legacy items show no linked controls", async ({ page }) => {
    await flag(false);
    try {
      const name = uniqueDescription("legacy parity");
      await seedSubsidyItem(name, "receipt_received");
      await page.goto("/subsidies/manage");
      const row = page.getByRole("row").filter({ hasText: name }).first();
      await expect(row).toBeVisible();
      await expect(row).toContainText("受領済にできるのは領収書提出済からのみです。");
      await expect(row).not.toContainText("提出済（ロック）");
      await row.getByRole("button", { name: `詳細（${name}）`, exact: true }).click();
      await expect(page.getByText("支援課への提出記録", { exact: true })).toHaveCount(0);
      await expect(page.getByRole("button", { name: "紐付けを訂正" })).toHaveCount(0);
      const dialog = await openStatusDialog(page, name, "領収書提出済");
      await dialog.getByRole("button", { name: "変更内容を確認", exact: true }).click();
      await expect(dialog.getByText("確認結果: 変更可能", { exact: true })).toBeVisible();
      await expect(dialog.getByText("確認済み購入額", { exact: true })).toHaveCount(0);
      await expect(dialog.getByRole("checkbox")).toHaveCount(0);
    } finally { await flag(true); }
  });
});
