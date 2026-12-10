import { test, expect, type Locator, type Page, type Request } from "@playwright/test";
import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { createServerClient } from "@supabase/ssr";
import type { Database } from "../lib/database.types";
import { authPath, localAdmin, groups, setupMetadata, uniqueDescription, openLedger, transactionRow, seedSubsidyItem, type UserRole } from "./support";

// PR7 7b: 支援課入金 (grant) registration, confirmation, cancellation,
// completion and the admin recording-error correction, through
// /subsidies/manage. Fixtures are filed linked items (領収書提出済, locked)
// with a confirmed 12,000 yen purchase against a 10,000 yen 算定額. The flag is
// needed only to create grants; the suite restores 'false' afterwards.

const APPROVED = 10000;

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
async function itemState(itemId: string) {
  const { data, error } = await localAdmin().from("subsidy_items").select("id, status, version, filing_locked").eq("id", itemId).single();
  if (error || !data) throw error;
  return data;
}
async function expectedItems(itemIds: string[]) {
  return Promise.all(itemIds.map(async (id) => {
    const item = await itemState(id);
    return { id: item.id, status: item.status, version: item.version };
  }));
}
async function grantTx(transactionId: string) {
  const { data, error } = await localAdmin().from("transactions")
    .select("id, version, approval_status, amount, created_by, approved_by, deleted_at, description").eq("id", transactionId).single();
  if (error || !data) throw error;
  return data;
}
async function receiptPaths(ownerId: string): Promise<string[]> {
  const { data, error } = await localAdmin().storage.from("receipts").list(ownerId, { limit: 1000 });
  if (error) throw error;
  return (data ?? []).map((object) => `${ownerId}/${object.name}`).sort();
}
async function waitForNewReceipt(ownerId: string, previousPaths: string[]): Promise<string> {
  let newPath = "";
  await expect.poll(async () => {
    const current = await receiptPaths(ownerId);
    const added = current.filter((path) => !previousPaths.includes(path));
    newPath = added[0] ?? "";
    return added.length;
  }).toBe(1);
  return newPath;
}
async function expectReceiptRemoved(path: string): Promise<void> {
  const ownerId = path.slice(0, path.lastIndexOf("/"));
  const previous = (await receiptPaths(ownerId)).filter((current) => current !== path);
  await expect.poll(() => receiptPaths(ownerId)).toEqual(previous);
}
async function fillGrantEntry(dialog: Locator, itemName: string, description: string, date: string, walletId: string, filename: string): Promise<void> {
  await dialog.getByLabel("会計グループ", { exact: true }).selectOption({ label: groups.team.name });
  await dialog.getByRole("checkbox", { name: `配分する（${itemName}）`, exact: true }).check();
  await dialog.getByLabel(`配分額（${itemName}）`, { exact: true }).fill("1000");
  await dialog.getByLabel("入金日", { exact: true }).fill(date);
  await dialog.getByLabel("入金額（円）", { exact: true }).fill("1000");
  await dialog.getByLabel("入金先の財布", { exact: true }).selectOption(walletId);
  await dialog.getByLabel("摘要", { exact: true }).fill(description);
  await dialog.locator('input[type="file"]').setInputFiles(`e2e/fixtures/${filename}`);
  await expect(dialog.getByText(filename, { exact: false })).toBeVisible();
}
async function setStatus(itemId: string, to: Database["public"]["Enums"]["subsidy_status"], extra: { p_reason?: string; p_partial_purchase_confirmed?: boolean } = {}) {
  const item = await itemState(itemId);
  const { error } = await (await actor("accounting")).rpc("set_subsidy_status", {
    p_id: itemId, p_expected_from: item.status, p_expected_version: item.version, p_to: to, p_dry_run: false, ...extra,
  });
  if (error) throw error;
}
/** A filed linked item: approved, 12,000 yen confirmed purchase, 領収書提出済 with the filing lock. */
async function filedItem(name: string, applicant: UserRole = "memberA"): Promise<string> {
  const metadata = await setupMetadata();
  const itemId = randomUUID();
  const { error } = await localAdmin().from("subsidy_items").insert({
    id: itemId, category: "activity", term: 1, expense_type: "equipment", name, requested_amount: 15000, approved_amount: APPROVED,
    applicant_id: metadata.userIds[applicant], accounting_group_id: groups.team.id, fiscal_year_id: metadata.fiscalYear,
    status: "approved", ledger_mode: "linked", filing_locked: false, justification: "PR7 local E2E",
  });
  if (error) throw error;
  const receiptPath = `${metadata.userIds[applicant]}/${randomUUID()}.pdf`;
  const { error: uploadError } = await localAdmin().storage.from("receipts").upload(receiptPath, await readFile("e2e/fixtures/receipt.pdf"), { contentType: "application/pdf" });
  if (uploadError) throw uploadError;
  const purchaseId = randomUUID();
  const { error: purchaseError } = await (await actor(applicant)).rpc("record_subsidy_purchase", {
    p_transaction_id: purchaseId,
    p_purchase: { date: metadata.date, amount: 15000, accounting_group_id: groups.team.id, description: name, receipt_url: receiptPath, remarks: null },
    p_allocations: [{ subsidy_item_id: itemId, allocated_amount: 12000 }], p_expected_items: await expectedItems([itemId]),
  });
  if (purchaseError) throw purchaseError;
  const { data: purchase } = await localAdmin().from("transactions").select("version").eq("id", purchaseId).single();
  const { error: decideError } = await (await actor("accounting")).rpc("decide_linked_purchase", {
    p_transaction_id: purchaseId, p_expected_tx_version: purchase?.version ?? 1, p_decision: "approve",
    p_financial_account_id: metadata.financialAccountId, p_expected_items: await expectedItems([itemId]),
    p_receipt_confirmations: [], p_reason: "",
  });
  if (decideError) throw decideError;
  await setStatus(itemId, "receipt_received", { p_partial_purchase_confirmed: true });
  await setStatus(itemId, "receipt_submitted", { p_reason: "支援課へ提出" });
  return itemId;
}
/** Registers a pending grant as 会計 through the RPC (the UI path is covered separately). */
async function createGrant(allocations: { itemId: string; amount: number }[], description = uniqueDescription("grant")): Promise<string> {
  const metadata = await setupMetadata();
  const transactionId = randomUUID();
  const { error } = await (await actor("accounting")).rpc("create_subsidy_grant", {
    p_transaction_id: transactionId,
    p_grant: {
      date: metadata.date, amount: allocations.reduce((sum, row) => sum + row.amount, 0), accounting_group_id: groups.team.id,
      financial_account_id: metadata.financialAccountId, description, receipt_url: null, remarks: null, reason: null,
    },
    p_allocations: allocations.map((row) => ({ subsidy_item_id: row.itemId, allocated_amount: row.amount })),
    p_expected_items: await expectedItems(allocations.map((row) => row.itemId)),
  });
  if (error) throw error;
  return transactionId;
}
async function confirmGrant(transactionId: string, itemIds: string[], complete: boolean, reason?: string): Promise<void> {
  const tx = await grantTx(transactionId);
  const { error } = await (await actor("accounting")).rpc("confirm_subsidy_grant", {
    p_transaction_id: transactionId, p_expected_tx_version: tx.version,
    p_item_completions: itemIds.map((id) => ({ subsidy_item_id: id, complete })),
    p_expected_items: await expectedItems(itemIds), ...(reason ? { p_reason: reason } : {}), p_dry_run: false,
  });
  if (error) throw error;
}
/** Grant links of a transaction, read as the admin through RLS (service_role has no grant on links). */
async function grantLinks(transactionId: string) {
  const { data, error } = await (await actor("admin")).from("subsidy_item_links")
    .select("subsidy_item_id, allocated_amount, role").eq("transaction_id", transactionId).order("subsidy_item_id");
  if (error) throw error;
  return data;
}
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
/** Opens the item's detail on /subsidies/manage and returns its grant section. */
async function grantSection(page: Page, name: string, mobile = false): Promise<Locator> {
  await page.goto("/subsidies/manage");
  if (mobile) {
    const card = page.locator('[data-slot="collapsible"]').filter({ hasText: name }).first();
    await card.getByRole("button", { name: "詳細", exact: true }).click();
  } else {
    await page.getByRole("row").filter({ hasText: name }).first().getByRole("button", { name: `詳細（${name}）`, exact: true }).click();
  }
  const section = page.getByLabel(`${name}の支援課入金`, { exact: true });
  await expect(section).toBeVisible();
  return section;
}
function historyEntry(section: Locator, stateLabel: string): Locator {
  return section.getByRole("listitem").filter({ hasText: stateLabel });
}

test.describe("subsidy grants (PR7)", () => {
  test.use({ storageState: authPath("accounting") });
  test.beforeAll(async () => { await flag(true); });
  test.afterAll(async () => {
    await flag(false);
    const { data, error } = await localAdmin().from("system_config").select("value").eq("key", "subsidy_linked_ledger_enabled").single();
    expect(error).toBeNull(); expect(data?.value).toBe("false");
  });

  test("1: the same 会計 registers an installment and confirms it once, keeping the item submitted", async ({ page }) => {
    const metadata = await setupMetadata();
    const name = uniqueDescription("grant installment");
    const itemId = await filedItem(name);
    const description = uniqueDescription("grant entry");
    await page.goto("/subsidies/manage");
    await page.getByRole("button", { name: "支援課入金を登録", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "支援課入金を登録" });
    await expect(dialog.getByText("受領見込みは自動計算しません", { exact: false })).toBeVisible();
    await dialog.getByLabel("会計グループ", { exact: true }).selectOption({ label: groups.team.name });
    await dialog.getByRole("checkbox", { name: `配分する（${name}）`, exact: true }).check();
    // No amount is prefilled from a formula (Q4 = C).
    await expect(dialog.getByLabel(`配分額（${name}）`, { exact: true })).toHaveValue("");
    await dialog.getByLabel(`配分額（${name}）`, { exact: true }).fill("6000");
    await dialog.getByLabel("入金日", { exact: true }).fill(metadata.date);
    await dialog.getByLabel("入金額（円）", { exact: true }).fill("6000");
    await dialog.getByLabel("入金先の財布", { exact: true }).selectOption(metadata.financialAccountId);
    await dialog.getByLabel("摘要", { exact: true }).fill(description);
    await dialog.getByRole("button", { name: "入金を登録", exact: true }).click();
    await expect(dialog.getByText("入金を登録しました（入金確認待ち）。", { exact: true })).toBeVisible();
    const { data: created } = await localAdmin().from("transactions").select("id").eq("description", description);
    expect(created).toHaveLength(1);
    const transactionId = created![0].id;
    expect(await grantTx(transactionId)).toMatchObject({ approval_status: "pending", amount: 6000, created_by: metadata.userIds.accounting });

    await dialog.getByRole("button", { name: "続けて入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    const completion = confirm.getByRole("checkbox", { name: `この品目の入金を完了する（${name}）`, exact: true });
    await expect(completion).not.toBeChecked();
    const execute = confirm.getByRole("button", { name: "分割入金として確認", exact: true });
    await expect(execute).toBeDisabled();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("確認結果: 実行できます", { exact: true })).toBeVisible();
    expect(await clickTwiceInOneFrame(page, execute, "expected_tx_version", () => expect(confirm).toBeHidden())).toBe(1);

    expect(await grantTx(transactionId)).toMatchObject({ approval_status: "received", approved_by: metadata.userIds.accounting });
    expect((await itemState(itemId)).status).toBe("receipt_submitted");
    const section = await grantSection(page, name);
    await expect(historyEntry(section, "確認済み")).toHaveCount(1);
    await expect(section).toContainText("実受領額");
    await expect(section).not.toContainText("受領見込み額");
  });

  test("7b N3: a definite invalid-input response clears the overpayment acknowledgement and preview", async ({ page }) => {
    const name = uniqueDescription("grant stale acknowledgement");
    const itemId = await filedItem(name);
    const transactionId = await createGrant([{ itemId, amount: 12000 }]);
    const section = await grantSection(page, name);
    await historyEntry(section, "入金確認待ち").getByRole("button", { name: "入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    await confirm.getByRole("checkbox", { name: `この品目の入金を完了する（${name}）`, exact: true }).check();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("実受領額が算定額を上回ります。", { exact: true })).toBeVisible();

    const acknowledgement = confirm.getByRole("checkbox", {
      name: "算定額または確認済みの購入額を上回る入金であることを確認しました（実際の金額のまま記録します）",
      exact: true,
    });
    await acknowledgement.check();
    await confirm.getByLabel(/^理由/).fill("支援課の確定額が算定額を上回ったため");
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("確認結果: 実行できます", { exact: true })).toBeVisible();

    const current = await itemState(itemId);
    const { error } = await localAdmin().from("subsidy_items")
      .update({ remarks: "concurrent edit before grant confirmation" }).eq("id", itemId);
    expect(error).toBeNull();
    expect((await itemState(itemId)).version).toBeGreaterThan(current.version);

    let actionRequests = 0;
    let injected = false;
    await page.route("**/subsidies/manage**", async (route) => {
      const request = route.request();
      if (!injected && request.method() === "POST" && request.headers()["next-action"]
        && (request.postData() ?? "").includes(transactionId)) {
        injected = true;
        actionRequests += 1;
        const response = await route.fetch();
        const body = await response.text();
        expect(body).toContain("subsidy_grant_conflict");
        await route.fulfill({ response, body: body.replaceAll("subsidy_grant_conflict", "subsidy_invalid_input") });
        return;
      }
      await route.continue();
    });

    await confirm.getByRole("button", { name: "入金を確認して受領を完了", exact: true }).click();
    await expect(confirm.getByText("確認内容が変わりました。確認し直してください", { exact: true })).toBeVisible();
    await expect(acknowledgement).toHaveCount(0);
    await expect(confirm.getByText("確認結果: 実行できます", { exact: true })).toHaveCount(0);
    await expect(confirm.getByRole("button", { name: "入金を確認して受領を完了", exact: true })).toBeDisabled();
    expect(injected).toBe(true);
    expect(actionRequests).toBe(1);
    expect((await grantTx(transactionId)).approval_status).toBe("pending");
  });

  test("7b N5: removes grant evidence on definite failure, file change and close, and keeps uncertain evidence", async ({ page }) => {
    const metadata = await setupMetadata();
    const ownerId = metadata.userIds.accounting;
    const failedName = uniqueDescription("grant evidence definite failure");
    const failedItemId = await filedItem(failedName);
    await page.goto("/subsidies/manage");
    await page.getByRole("button", { name: "支援課入金を登録", exact: true }).click();
    const failedDialog = page.getByRole("dialog", { name: "支援課入金を登録" });
    await fillGrantEntry(failedDialog, failedName, uniqueDescription("grant definite create"), metadata.date, metadata.financialAccountId, "receipt.pdf");
    const beforeDefinite = await receiptPaths(ownerId);
    const versionBeforeFailure = (await itemState(failedItemId)).version;
    const { error: staleError } = await localAdmin().from("subsidy_items")
      .update({ remarks: "concurrent edit before grant creation" }).eq("id", failedItemId);
    expect(staleError).toBeNull();
    expect((await itemState(failedItemId)).version).toBeGreaterThan(versionBeforeFailure);
    await failedDialog.getByRole("button", { name: "入金を登録", exact: true }).click();
    await expect(failedDialog.getByRole("alert")).toContainText("再読み込み");
    await expect.poll(() => receiptPaths(ownerId)).toEqual(beforeDefinite);

    const uncertainName = uniqueDescription("grant evidence uncertain");
    const uncertainItemId = await filedItem(uncertainName);
    await page.goto("/subsidies/manage");
    await page.getByRole("button", { name: "支援課入金を登録", exact: true }).click();
    const uncertainDialog = page.getByRole("dialog", { name: "支援課入金を登録" });
    const description = uniqueDescription("grant uncertain create");
    await fillGrantEntry(uncertainDialog, uncertainName, description, metadata.date, metadata.financialAccountId, "receipt.pdf");
    const beforeUncertain = await receiptPaths(ownerId);
    let intercepted = 0;
    await page.route("**/subsidies/manage**", async (route) => {
      const request = route.request();
      if (request.method() === "POST" && request.headers()["next-action"]
        && (request.postData() ?? "").includes(description)) {
        intercepted += 1;
        await route.abort("failed");
        return;
      }
      await route.continue();
    });
    await uncertainDialog.getByRole("button", { name: "入金を登録", exact: true }).click();
    await expect(uncertainDialog.getByRole("alert")).toContainText("反映されたか確認できませんでした");
    const firstReceipt = await waitForNewReceipt(ownerId, beforeUncertain);
    const { error: firstReceiptError } = await localAdmin().storage.from("receipts").download(firstReceipt);
    expect(firstReceiptError).toBeNull();

    await uncertainDialog.getByRole("button", { name: "新しい入金として入力し直す", exact: true }).click();
    await expect(uncertainDialog.getByText("receipt.pdf", { exact: false })).toBeVisible();
    await uncertainDialog.locator('input[type="file"]').setInputFiles("e2e/fixtures/receipt.png");
    await expect(uncertainDialog.getByText("receipt.png", { exact: false })).toBeVisible();
    await expectReceiptRemoved(firstReceipt);

    const beforeSecondUncertain = await receiptPaths(ownerId);
    await uncertainDialog.getByRole("button", { name: "入金を登録", exact: true }).click();
    await expect(uncertainDialog.getByRole("alert")).toContainText("反映されたか確認できませんでした");
    const secondReceipt = await waitForNewReceipt(ownerId, beforeSecondUncertain);
    const { error: secondReceiptError } = await localAdmin().storage.from("receipts").download(secondReceipt);
    expect(secondReceiptError).toBeNull();
    expect(intercepted).toBe(2);

    await uncertainDialog.getByRole("button", { name: "新しい入金として入力し直す", exact: true }).click();
    await uncertainDialog.getByRole("button", { name: "閉じる", exact: true }).click();
    await expect(uncertainDialog).toBeHidden();
    await expectReceiptRemoved(secondReceipt);
    expect((await itemState(uncertainItemId)).status).toBe("receipt_submitted");
  });

  test("2: one grant is shared by two items of different applicants in the same group", async ({ page }) => {
    const metadata = await setupMetadata();
    const nameA = uniqueDescription("grant shared A");
    const nameB = uniqueDescription("grant shared B");
    const itemA = await filedItem(nameA, "memberA");
    const itemB = await filedItem(nameB, "memberB");
    const description = uniqueDescription("grant lump sum");
    await page.goto("/subsidies/manage");
    await page.getByRole("button", { name: "支援課入金を登録", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "支援課入金を登録" });
    await dialog.getByLabel("会計グループ", { exact: true }).selectOption({ label: groups.team.name });
    await dialog.getByRole("checkbox", { name: `配分する（${nameA}）`, exact: true }).check();
    await dialog.getByRole("checkbox", { name: `配分する（${nameB}）`, exact: true }).check();
    await dialog.getByLabel(`配分額（${nameA}）`, { exact: true }).fill("4000");
    await dialog.getByLabel(`配分額（${nameB}）`, { exact: true }).fill("3000");
    await dialog.getByLabel("入金日", { exact: true }).fill(metadata.date);
    await dialog.getByLabel("入金額（円）", { exact: true }).fill("7500");
    // A mismatch between amount and allocations blocks the registration.
    await expect(dialog.getByRole("button", { name: "入金を登録", exact: true })).toBeDisabled();
    await dialog.getByLabel("入金額（円）", { exact: true }).fill("7000");
    await dialog.getByLabel("入金先の財布", { exact: true }).selectOption(metadata.financialAccountId);
    await dialog.getByLabel("摘要", { exact: true }).fill(description);
    await dialog.getByRole("button", { name: "入金を登録", exact: true }).click();
    await expect(dialog.getByText("入金を登録しました（入金確認待ち）。", { exact: true })).toBeVisible();
    await dialog.getByRole("button", { name: "閉じる", exact: true }).first().click();

    const { data: created } = await localAdmin().from("transactions").select("id").eq("description", description);
    expect(created).toHaveLength(1);
    expect(await grantLinks(created![0].id)).toEqual([
      { subsidy_item_id: itemA, allocated_amount: 4000, role: "grant" },
      { subsidy_item_id: itemB, allocated_amount: 3000, role: "grant" },
    ].sort((a, b) => a.subsidy_item_id.localeCompare(b.subsidy_item_id)));
    const section = await grantSection(page, nameB);
    await expect(historyEntry(section, "入金確認待ち")).toContainText("2品目に配分");
    await expect(page.getByRole("row").filter({ hasText: nameA }).first()).toContainText("入金確認待ち");
  });

  test("3: a partial receipt stays submitted; an explicit final receipt completes the item", async ({ page }) => {
    const name = uniqueDescription("grant final");
    const itemId = await filedItem(name);
    await confirmGrant(await createGrant([{ itemId, amount: 6000 }]), [itemId], false);
    expect((await itemState(itemId)).status).toBe("receipt_submitted");
    const final = await createGrant([{ itemId, amount: APPROVED - 6000 }]);

    const section = await grantSection(page, name);
    await historyEntry(section, "入金確認待ち").getByRole("button", { name: "入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    await confirm.getByRole("checkbox", { name: `この品目の入金を完了する（${name}）`, exact: true }).check();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("確認結果: 実行できます", { exact: true })).toBeVisible();
    await confirm.getByRole("button", { name: "入金を確認して受領を完了", exact: true }).click();
    await expect(confirm).toBeHidden();
    expect((await itemState(itemId)).status).toBe("paid");
    expect((await grantTx(final)).approval_status).toBe("received");
  });

  test("4: a short final payment needs a reason", async ({ page }) => {
    const name = uniqueDescription("grant short");
    const itemId = await filedItem(name);
    await confirmGrant(await createGrant([{ itemId, amount: 6000 }]), [itemId], false);
    const final = await createGrant([{ itemId, amount: 3000 }]);

    const section = await grantSection(page, name);
    await historyEntry(section, "入金確認待ち").getByRole("button", { name: "入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    await confirm.getByRole("checkbox", { name: `この品目の入金を完了する（${name}）`, exact: true }).check();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("実受領額が算定額より少ないまま受領を完了します。理由を記録してください。", { exact: true })).toBeVisible();
    const execute = confirm.getByRole("button", { name: "入金を確認して受領を完了", exact: true });
    await expect(execute).toBeDisabled();
    await confirm.getByLabel(/^理由/).fill("支援課の確定額が算定額より少なかったため");
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await execute.click();
    await expect(confirm).toBeHidden();
    expect((await itemState(itemId)).status).toBe("paid");
    expect(await grantTx(final)).toMatchObject({ approval_status: "received", amount: 3000 });
  });

  test("5: an overpayment needs a reason and an acknowledgement and is recorded at its actual amount", async ({ page }) => {
    const name = uniqueDescription("grant over");
    const itemId = await filedItem(name);
    const grant = await createGrant([{ itemId, amount: 12000 }]);

    const section = await grantSection(page, name);
    await historyEntry(section, "入金確認待ち").getByRole("button", { name: "入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    await confirm.getByRole("checkbox", { name: `この品目の入金を完了する（${name}）`, exact: true }).check();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("実受領額が算定額を上回ります。", { exact: true })).toBeVisible();
    const execute = confirm.getByRole("button", { name: "入金を確認して受領を完了", exact: true });
    await expect(execute).toBeDisabled();
    const acknowledgement = confirm.getByRole("checkbox", { name: "算定額または確認済みの購入額を上回る入金であることを確認しました（実際の金額のまま記録します）", exact: true });
    await acknowledgement.check();
    await confirm.getByLabel(/^理由/).fill("支援課の確定額が算定額を上回ったため");
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("確認結果: 実行できます", { exact: true })).toBeVisible();
    await execute.click();
    await expect(confirm).toBeHidden();
    expect(await grantTx(grant)).toMatchObject({ approval_status: "received", amount: 12000 });
    expect((await itemState(itemId)).status).toBe("paid");
  });

  test("6: a wrong pending grant is cancelled, replaced under a new registration number and confirmed", async ({ page }) => {
    const name = uniqueDescription("grant replace");
    const itemId = await filedItem(name);
    const wrong = await createGrant([{ itemId, amount: 5000 }]);

    const section = await grantSection(page, name);
    await historyEntry(section, "入金確認待ち").getByRole("button", { name: "取消", exact: true }).click();
    const cancel = page.getByRole("dialog", { name: "未確認の入金を取消" });
    await expect(cancel.getByRole("button", { name: "入金を取消", exact: true })).toBeDisabled();
    await cancel.getByLabel("取消理由（必須）", { exact: true }).fill("金額の入力誤り");
    await cancel.getByRole("button", { name: "取消内容を確認", exact: true }).click();
    await cancel.getByRole("button", { name: "入金を取消", exact: true }).click();
    await expect(cancel.getByText("入金を取消しました。", { exact: false })).toBeVisible();
    expect((await grantTx(wrong)).approval_status).toBe("rejected");

    await cancel.getByRole("button", { name: "内容をコピーして新しい入金を登録", exact: true }).click();
    const entry = page.getByRole("dialog", { name: "支援課入金を登録" });
    await expect(entry.getByLabel(`配分額（${name}）`, { exact: true })).toHaveValue("5000");
    await entry.getByLabel(`配分額（${name}）`, { exact: true }).fill("6000");
    await entry.getByLabel("入金額（円）", { exact: true }).fill("6000");
    const description = uniqueDescription("grant replacement");
    await entry.getByLabel("摘要", { exact: true }).fill(description);
    await entry.getByRole("button", { name: "入金を登録", exact: true }).click();
    await expect(entry.getByText("入金を登録しました（入金確認待ち）。", { exact: true })).toBeVisible();
    await entry.getByRole("button", { name: "続けて入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await confirm.getByRole("button", { name: "分割入金として確認", exact: true }).click();
    await expect(confirm).toBeHidden();

    const { data: replacement } = await localAdmin().from("transactions").select("id, approval_status, amount").eq("description", description);
    expect(replacement).toHaveLength(1);
    expect(replacement![0]).toMatchObject({ approval_status: "received", amount: 6000 });
    expect(replacement![0].id).not.toBe(wrong);
    expect((await grantTx(wrong)).approval_status).toBe("rejected");
    await expect(historyEntry(section, "入金取消")).toHaveCount(1);
  });

  test("7: moving paid back keeps the income with 修正中; completing with recorded grants restores paid without a new grant", async ({ page }) => {
    const name = uniqueDescription("grant correction");
    const itemId = await filedItem(name);
    const grant = await createGrant([{ itemId, amount: APPROVED }]);
    await confirmGrant(grant, [itemId], true);
    expect((await itemState(itemId)).status).toBe("paid");
    await setStatus(itemId, "receipt_submitted", { p_reason: "支援課へ内容確認中", p_partial_purchase_confirmed: true });
    const before = await grantTx(grant);

    const section = await grantSection(page, name);
    await expect(page.getByRole("row").filter({ hasText: name }).first()).toContainText("修正中");
    await expect(section).toContainText("入金記録は保持されています");
    await section.getByRole("button", { name: "記録済みの入金で受領を完了", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "記録済みの入金で受領を完了" });
    await dialog.getByLabel("理由（必須）", { exact: true }).fill("内容確認が終わったため");
    await dialog.getByRole("button", { name: "完了内容を確認", exact: true }).click();
    await expect(dialog.getByText("確認結果: 実行できます", { exact: true })).toBeVisible();
    await dialog.getByRole("button", { name: "受領を完了", exact: true }).click();
    await expect(dialog).toBeHidden();

    expect((await itemState(itemId)).status).toBe("paid");
    expect(await grantTx(grant)).toEqual(before);
    const { data: links, error } = await (await actor("admin")).from("subsidy_item_links").select("transaction_id").eq("subsidy_item_id", itemId).eq("role", "grant");
    expect(error).toBeNull();
    expect(links).toEqual([{ transaction_id: grant }]);
  });

  test("8: another pending grant prevents completing the item", async ({ page }) => {
    const name = uniqueDescription("grant sibling");
    const itemId = await filedItem(name);
    const first = await createGrant([{ itemId, amount: 3000 }], uniqueDescription("grant first"));
    const second = await createGrant([{ itemId, amount: 3000 }], uniqueDescription("grant second"));

    const section = await grantSection(page, name);
    const entries = historyEntry(section, "入金確認待ち");
    await expect(entries).toHaveCount(2);
    await entries.first().getByRole("button", { name: "入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    const completion = confirm.getByRole("checkbox", { name: `この品目の入金を完了する（${name}）`, exact: true });
    await completion.check();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByText("この品目には未確認の入金があります", { exact: false })).toBeVisible();
    await expect(confirm.getByRole("button", { name: "入金を確認して受領を完了", exact: true })).toBeDisabled();
    // Unchecking drops the preview; a split confirmation remains possible.
    await completion.uncheck();
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await expect(confirm.getByRole("button", { name: "分割入金として確認", exact: true })).toBeEnabled();
    await confirm.getByRole("button", { name: "分割入金として確認", exact: true }).click();
    await expect(confirm).toBeHidden();
    expect((await itemState(itemId)).status).toBe("receipt_submitted");
    // History order depends on ids: exactly one of the two grants was confirmed.
    const statuses = [(await grantTx(first)).approval_status, (await grantTx(second)).approval_status].sort();
    expect(statuses).toEqual(["pending", "received"]);
  });

  test("9: the admin recording-error correction reopens the paid item and keeps the history", async ({ browser }) => {
    const name = uniqueDescription("grant void");
    const itemId = await filedItem(name);
    const grant = await createGrant([{ itemId, amount: APPROVED }]);
    await confirmGrant(grant, [itemId], true);

    const context = await browser.newContext({ storageState: authPath("admin") });
    try {
      const page = await context.newPage();
      const section = await grantSection(page, name);
      await historyEntry(section, "確認済み").getByRole("button", { name: "記録を訂正", exact: true }).click();
      const dialog = page.getByRole("dialog", { name: "入金確認の記録を訂正" });
      await dialog.getByLabel("訂正理由（必須）", { exact: true }).fill("同じ入金を重複して確認したため");
      await dialog.getByRole("button", { name: "訂正内容を確認", exact: true }).click();
      await expect(dialog.getByText("受領済の品目は領収書提出済に戻ります。", { exact: false }).last()).toBeVisible();
      const execute = dialog.getByRole("button", { name: "記録を訂正", exact: true });
      await expect(execute).toBeDisabled();
      await dialog.getByRole("checkbox", { name: "これは実際の返金ではなく、入金記録の誤りの訂正です。出納帳・予算・財布の受領額からこの記録が除かれます。", exact: true }).check();
      await dialog.getByRole("button", { name: "訂正内容を確認", exact: true }).click();
      await execute.click();
      await expect(dialog).toBeHidden();

      expect(await itemState(itemId)).toMatchObject({ status: "receipt_submitted", filing_locked: true });
      expect(await grantTx(grant)).toMatchObject({ approval_status: "rejected", amount: APPROVED, deleted_at: null });
      expect(await grantLinks(grant)).toEqual([{ subsidy_item_id: itemId, allocated_amount: APPROVED, role: "grant" }]);
      await expect(historyEntry(section, "確認取消")).toHaveCount(1);
    } finally { await context.close(); }
  });

  test("10: 会計 cannot correct a confirmed grant and an applicant cannot change grants", async ({ page }) => {
    const name = uniqueDescription("grant permissions");
    const itemId = await filedItem(name);
    const confirmed = await createGrant([{ itemId, amount: 4000 }]);
    await confirmGrant(confirmed, [itemId], false);
    const pending = await createGrant([{ itemId, amount: 2000 }]);

    const section = await grantSection(page, name);
    await expect(historyEntry(section, "確認済み")).toHaveCount(1);
    await expect(section.getByRole("button", { name: "記録を訂正" })).toHaveCount(0);

    const confirmedTx = await grantTx(confirmed);
    const { error: voidError } = await (await actor("accounting")).rpc("void_subsidy_grant", {
      p_transaction_id: confirmed, p_expected_tx_version: confirmedTx.version, p_expected_items: await expectedItems([itemId]),
      p_reason: "訂正", p_recording_error_confirmed: true, p_dry_run: false,
    });
    expect(voidError).not.toBeNull();
    expect((await grantTx(confirmed)).approval_status).toBe("received");

    const pendingTx = await grantTx(pending);
    const applicant = await actor("memberA");
    const { error: confirmError } = await applicant.rpc("confirm_subsidy_grant", {
      p_transaction_id: pending, p_expected_tx_version: pendingTx.version,
      p_item_completions: [{ subsidy_item_id: itemId, complete: true }], p_expected_items: await expectedItems([itemId]), p_dry_run: false,
    });
    expect(confirmError).not.toBeNull();
    const { error: cancelError } = await applicant.rpc("cancel_subsidy_grant", {
      p_transaction_id: pending, p_expected_tx_version: pendingTx.version, p_expected_items: await expectedItems([itemId]),
      p_reason: "取消", p_dry_run: false,
    });
    expect(cancelError).not.toBeNull();
    expect(await grantTx(pending)).toEqual(pendingTx);
  });

  test("11: with the flag off, registration is hidden but existing grants can still be confirmed", async ({ page }) => {
    const name = uniqueDescription("grant flag off");
    const itemId = await filedItem(name);
    const grant = await createGrant([{ itemId, amount: 5000 }]);
    await flag(false);
    try {
      const section = await grantSection(page, name);
      await expect(page.getByRole("button", { name: "支援課入金を登録", exact: true })).toHaveCount(0);
      await historyEntry(section, "入金確認待ち").getByRole("button", { name: "入金を確認", exact: true }).click();
      const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
      await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
      await confirm.getByRole("button", { name: "分割入金として確認", exact: true }).click();
      await expect(confirm).toBeHidden();
      expect((await grantTx(grant)).approval_status).toBe("received");
      const metadata = await setupMetadata();
      const { error } = await (await actor("accounting")).rpc("create_subsidy_grant", {
        p_transaction_id: randomUUID(),
        p_grant: { date: metadata.date, amount: 1000, accounting_group_id: groups.team.id, financial_account_id: metadata.financialAccountId, description: name, receipt_url: null, remarks: null, reason: null },
        p_allocations: [{ subsidy_item_id: itemId, allocated_amount: 1000 }], p_expected_items: await expectedItems([itemId]),
      });
      expect(error?.message).toBe("subsidy_linked_feature_disabled");
    } finally { await flag(true); }
  });

  test("12: flag-off legacy items show no grant controls", async ({ page }) => {
    await flag(false);
    try {
      const name = uniqueDescription("grant legacy parity");
      await seedSubsidyItem(name, "receipt_submitted");
      await page.goto("/subsidies/manage");
      await expect(page.getByRole("button", { name: "支援課入金を登録", exact: true })).toHaveCount(0);
      const row = page.getByRole("row").filter({ hasText: name }).first();
      await expect(row).toBeVisible();
      await expect(row).not.toContainText("入金確認待ち");
      await expect(row).not.toContainText("修正中");
      await expect(row).not.toContainText("詳細の支援課入金から");
      await row.getByRole("button", { name: `詳細（${name}）`, exact: true }).click();
      await expect(page.getByLabel(`${name}の支援課入金`, { exact: true })).toHaveCount(0);
    } finally { await flag(true); }
  });

  test("13: ledger rows of grants offer no ordinary approval, edit or delete controls", async ({ page }) => {
    const name = uniqueDescription("grant ledger");
    const itemId = await filedItem(name);
    const description = uniqueDescription("grant ledger entry");
    await createGrant([{ itemId, amount: 5000 }], description);
    await openLedger(page, groups.team.name);
    const row = transactionRow(page, description);
    await expect(row).toBeVisible();
    await expect(row).toContainText("支援課入金は支援金管理で確認・取消します");
    await expect(row.getByRole("button", { name: "承認する" })).toHaveCount(0);
    await expect(row.getByRole("button", { name: "メニューを開く" })).toHaveCount(0);
  });

  test("14: on a phone, a grant can be confirmed and another cancelled", async ({ page }) => {
    await page.setViewportSize({ width: 412, height: 915 });
    const name = uniqueDescription("grant mobile");
    const itemId = await filedItem(name);
    const toConfirm = await createGrant([{ itemId, amount: 4000 }], uniqueDescription("grant mobile confirm"));
    const toCancel = await createGrant([{ itemId, amount: 1000 }], uniqueDescription("grant mobile cancel"));

    let section = await grantSection(page, name, true);
    await section.getByRole("listitem").filter({ hasText: "4,000" }).getByRole("button", { name: "入金を確認", exact: true }).click();
    const confirm = page.getByRole("dialog", { name: "支援課入金を確認" });
    await confirm.getByRole("button", { name: "確認内容を表示", exact: true }).click();
    await confirm.getByRole("button", { name: "分割入金として確認", exact: true }).click();
    await expect(confirm).toBeHidden();
    expect((await grantTx(toConfirm)).approval_status).toBe("received");

    section = await grantSection(page, name, true);
    await historyEntry(section, "入金確認待ち").getByRole("button", { name: "取消", exact: true }).click();
    const cancel = page.getByRole("dialog", { name: "未確認の入金を取消" });
    await cancel.getByLabel("取消理由（必須）", { exact: true }).fill("重複して登録したため");
    await cancel.getByRole("button", { name: "取消内容を確認", exact: true }).click();
    await cancel.getByRole("button", { name: "入金を取消", exact: true }).click();
    await expect(cancel.getByText("入金を取消しました。", { exact: false })).toBeVisible();
    await cancel.getByRole("button", { name: "閉じる", exact: true }).first().click();
    expect((await grantTx(toCancel)).approval_status).toBe("rejected");
  });
});
