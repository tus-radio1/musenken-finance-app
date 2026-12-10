import { expect, test, type Locator, type Page, type Request } from "@playwright/test";
import { randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { authPath, groups, localAdmin, localUserClient, openLedger, seedExpense, seedSubsidyItem, setupMetadata, transactionRow, uniqueDescription } from "./support";

const flagKey = "subsidy_linked_ledger_enabled";

async function setFlag(enabled: boolean) {
  const { error } = await localAdmin().from("system_config").update({ value: String(enabled) }).eq("key", flagKey);
  if (error) throw error;
}

async function openPreview(page: Page, name: string) {
  await page.goto("/subsidies/manage/conversion");
  await page.getByText(name, { exact: false }).locator("../..").getByRole("button", { name: "プレビュー" }).click();
  return page.getByRole("dialog");
}

async function preview(page: Page, name: string) {
  const dialog = await openPreview(page, name);
  await dialog.getByRole("button", { name: "影響を確認する" }).click();
  await expect(dialog.getByText("移行は取り消せません。", { exact: true })).toBeVisible();
  return dialog;
}

async function finishConversion(dialog: Locator) {
  await dialog.getByRole("checkbox", { name: /内容を確認しました/ }).check();
  await dialog.getByRole("button", { name: "移行する" }).click();
  await expect(dialog).toBeHidden();
}

async function seedReceiptedExpense(description: string, amount: number): Promise<string> {
  const metadata = await setupMetadata();
  const transactionId = await seedExpense("memberA", description);
  const receiptPath = `${metadata.userIds.memberA}/${randomUUID()}.pdf`;
  const { error: uploadError } = await localAdmin().storage.from("receipts").upload(
    receiptPath, await readFile("e2e/fixtures/receipt.pdf"), { contentType: "application/pdf" },
  );
  if (uploadError) throw uploadError;
  const { error } = await localAdmin().from("transactions").update({ amount: -amount, receipt_url: receiptPath }).eq("id", transactionId);
  if (error) throw error;
  return transactionId;
}

async function fillCandidate(dialog: Locator, description: string, amount: number) {
  let allocation = dialog.getByRole("spinbutton", { name: new RegExp(description) });
  if (await allocation.count() === 0) {
    await dialog.getByRole("textbox", { name: "同じ会計グループの経費申請を検索" }).fill(description);
    await dialog.getByRole("button", { name: "経費申請を検索" }).click();
    allocation = dialog.getByRole("spinbutton", { name: new RegExp(description) });
  }
  await expect(allocation).toBeVisible();
  await allocation.fill(String(amount));
  await dialog.getByRole("button", { name: "影響を確認する" }).click();
}

async function budgetUsage() {
  const metadata = await setupMetadata();
  const accounting = await localUserClient("accounting");
  const { data, error } = await accounting.rpc("get_budget_usage", { p_fiscal_year_id: metadata.fiscalYear });
  if (error) throw error;
  const row = data.find((entry) => entry.accounting_group_id === groups.team.id);
  if (!row) throw new Error("E2E Team budget usage is missing");
  return row;
}

test.describe("旧方式からの移行", () => {
  test.use({ storageState: authPath("accounting") });
  let originalFlag: string;

  test.beforeEach(async () => {
    const { data, error } = await localAdmin().from("system_config").select("value").eq("key", flagKey).single();
    if (error || !data) throw error ?? new Error("Conversion flag is missing");
    originalFlag = data.value;
  });

  test.afterEach(async () => {
    if (originalFlag === undefined) return;
    const { error } = await localAdmin().from("system_config").update({ value: originalFlag }).eq("key", flagKey);
    if (error) throw error;
  });

  async function approvedItem(enabled: boolean) {
    await setFlag(enabled);
    const admin = localAdmin();
    const name = uniqueDescription("conversion");
    const id = await seedSubsidyItem(name, "approved");
    const { error } = await admin.from("subsidy_items")
      .update({ actual_amount: 0, receipt_url: null }).eq("id", id);
    if (error) throw error;
    return { id, name };
  }

  test("previews on mobile while the flag is off", async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    const { name } = await approvedItem(false);
    const dialog = await preview(page, name);
    await expect(dialog.getByText("新しい管理方式が有効になってから移行できます", { exact: true })).toHaveCount(1);
    await expect(dialog.getByRole("button", { name: "移行する" })).toBeDisabled();
  });

  test("requires a fresh preview and records the applied migration", async ({ page }) => {
    const { id, name } = await approvedItem(true);
    const dialog = await preview(page, name);
    await dialog.getByRole("textbox", { name: "理由" }).fill("年度内の移行");
    await expect(dialog.getByRole("button", { name: "移行する" })).toBeDisabled();
    await dialog.getByRole("button", { name: "影響を確認する" }).click();
    await dialog.getByRole("checkbox", { name: /内容を確認しました/ }).check();
    await dialog.getByRole("button", { name: "移行する" }).click();
    await expect(dialog).toBeHidden();
    // The conversion table is readable only through RLS (accounting/admin as
    // `authenticated`); service_role has no grant, so read it as that user.
    const accounting = await localUserClient("accounting");
    const { data, error } = await accounting.from("subsidy_item_conversions").select("reason").eq("subsidy_item_id", id).single();
    expect(error).toBeNull();
    expect(data?.reason).toBe("年度内の移行");
    const { data: item, error: itemError } = await localAdmin().from("subsidy_items").select("ledger_mode").eq("id", id).single();
    expect(itemError).toBeNull();
    expect(item?.ledger_mode).toBe("linked");
  });

  test("changing the purchase search text invalidates the confirmed preview", async ({ page }) => {
    const { name } = await approvedItem(true);
    const dialog = await preview(page, name);
    const acknowledgement = dialog.getByRole("checkbox", { name: /内容を確認しました/ });
    const execute = dialog.getByRole("button", { name: "移行する" });
    await acknowledgement.check();
    await expect(execute).toBeEnabled();

    await dialog.getByRole("textbox", { name: "同じ会計グループの経費申請を検索" }).fill("別の経費申請");

    await expect(dialog.getByText("確認結果: 実行できます", { exact: true })).toHaveCount(0);
    await expect(acknowledgement).not.toBeChecked();
    await expect(execute).toBeDisabled();
  });

  test("rapid repeated execute clicks submit one conversion action", async ({ page }) => {
    const { id, name } = await approvedItem(true);
    const dialog = await preview(page, name);
    await dialog.getByRole("checkbox", { name: /内容を確認しました/ }).check();
    const execute = dialog.getByRole("button", { name: "移行する" });
    await expect(execute).toBeEnabled();

    const actionRequests: Request[] = [];
    const countActions = (request: Request) => {
      if (request.method() === "POST" && request.headers()["next-action"]) actionRequests.push(request);
    };
    page.on("request", countActions);
    try {
      await execute.evaluate((element: HTMLElement) => { element.click(); element.click(); });
      await expect(dialog).toBeHidden();
    } finally {
      page.off("request", countActions);
    }

    expect(actionRequests).toHaveLength(1);
    const accounting = await localUserClient("accounting");
    const { data, error } = await accounting.from("subsidy_item_conversions")
      .select("id").eq("subsidy_item_id", id);
    expect(error).toBeNull();
    expect(data).toHaveLength(1);
  });

  test("removes the previewed virtual income from ledger and budget, then offers purchase recording to the applicant", async ({ browser, page }) => {
    const { name } = await approvedItem(true);
    const before = await budgetUsage();
    await openLedger(page, groups.team.name);
    const virtualIncome = page.getByText(`[支援金収入] ${name}`, { exact: true }).filter({ visible: true });
    await expect(virtualIncome).toBeVisible();
    const dialog = await preview(page, name);
    await expect(dialog.getByText(/収入 −¥2,000/)).toBeVisible();
    await finishConversion(dialog);

    await openLedger(page, groups.team.name);
    await expect(page.getByText(`[支援金収入] ${name}`, { exact: true }).filter({ visible: true })).toHaveCount(0);
    const after = await budgetUsage();
    expect(after.income - before.income).toBe(-2000);
    expect(after.expenses - before.expenses).toBe(0);
    expect(after.pending - before.pending).toBe(0);
    expect((after.income - before.income) - (after.expenses - before.expenses) - (after.pending - before.pending)).toBe(-2000);

    const context = await browser.newContext({ storageState: authPath("memberA") });
    try {
      const applicantPage = await context.newPage();
      await applicantPage.goto("/subsidies");
      const entry = applicantPage.getByRole("region", { name: "支援金の購入登録" }).locator("div.rounded").filter({ hasText: name });
      await expect(entry.getByRole("button", { name: "購入を記録" })).toBeVisible();
    } finally {
      await context.close();
    }
  });

  test("converts an unexecuted item with a pending expense and approves then reimburses it", async ({ browser, page }) => {
    await setFlag(true);
    const admin = localAdmin();
    const name = uniqueDescription("unexecuted conversion");
    const itemId = await seedSubsidyItem(name, "unexecuted");
    const expense = uniqueDescription("unexecuted reimbursement");
    const transactionId = await seedReceiptedExpense(expense, 1000);
    const dialog = await openPreview(page, name);
    await fillCandidate(dialog, expense, 1000);
    await finishConversion(dialog);

    const accounting = await localUserClient("accounting");
    const { data: conversion, error: conversionError } = await accounting.from("subsidy_item_conversions")
      .select("subsidy_item_id").eq("subsidy_item_id", itemId).single();
    expect(conversionError).toBeNull();
    expect(conversion?.subsidy_item_id).toBe(itemId);
    await openLedger(page, groups.team.name);
    const row = transactionRow(page, expense);
    await expect(row).toContainText("支援金対象外（未執行）");
    await row.locator("details > summary").click();
    await expect(row.getByText(`${name}: ¥1,000`, { exact: false })).toBeVisible();

    const memberContext = await browser.newContext({ storageState: authPath("memberA") });
    try {
      const applications = await memberContext.newPage();
      await applications.goto("/applications");
      const applicationRow = applications.getByRole("row").filter({ hasText: expense });
      await expect(applicationRow).toContainText(`支援金対象外（未執行）`);
      await applicationRow.locator("details > summary").click();
      await expect(applicationRow.getByText(`${name}: ¥1,000`, { exact: false })).toBeVisible();
    } finally {
      await memberContext.close();
    }

    await row.getByRole("button", { name: "承認する", exact: true }).click();
    const approval = page.getByRole("dialog", { name: "支援金の購入を承認" });
    await approval.getByLabel("財布", { exact: true }).selectOption((await setupMetadata()).financialAccountId);
    for (const checkbox of await approval.getByRole("checkbox").all()) await checkbox.check();
    await approval.getByRole("button", { name: "実行する", exact: true }).click();
    await expect(approval).toBeHidden();
    await row.getByRole("button", { name: "返金済みにする", exact: true }).click();
    const reimbursement = page.getByRole("dialog", { name: "返金済みにする", exact: true });
    await reimbursement.getByRole("button", { name: "実行する", exact: true }).click();
    await expect(reimbursement).toBeHidden();
    const { data: transaction, error } = await admin.from("transactions").select("approval_status").eq("id", transactionId).single();
    expect(error).toBeNull();
    expect(transaction?.approval_status).toBe("refunded");
  });

  test("requires an attachment for actual expenses and receipt_without_actual items", async ({ page }) => {
    await setFlag(true);
    for (const variant of [
      { label: "actual expense", actualAmount: 1000, hasReceipt: false },
      { label: "receipt without actual", actualAmount: 0, hasReceipt: true },
    ]) {
      const name = uniqueDescription(variant.label);
      const itemId = await seedSubsidyItem(name, "approved");
      const { error } = await localAdmin().from("subsidy_items").update({
        actual_amount: variant.actualAmount,
        receipt_url: variant.hasReceipt ? "e2e-retained-receipt.pdf" : null,
      }).eq("id", itemId);
      if (error) throw error;

      let dialog = await openPreview(page, name);
      await expect(dialog.getByText("紐付ける経費申請（移行に必須）", { exact: true })).toBeVisible();
      await dialog.getByRole("button", { name: "影響を確認する" }).click();
      // Without an attachment the RPC itself must block: the purchase-required
      // blocker is listed and the acknowledgement cannot even be checked.
      await expect(dialog.getByText(/購入に対応する経費申請を選んでください/)).toBeVisible();
      await expect(dialog.getByRole("checkbox", { name: /内容を確認しました/ })).toBeDisabled();
      await expect(dialog.getByRole("button", { name: "移行する" })).toBeDisabled();
      const amount = variant.actualAmount || 1000;
      const expense = uniqueDescription(`${variant.label} candidate`);
      const transactionId = await seedReceiptedExpense(expense, amount);
      const before = await budgetUsage();
      await page.goto("/subsidies/manage/conversion");
      dialog = await openPreview(page, name);
      await fillCandidate(dialog, expense, amount);
      await dialog.getByRole("checkbox", { name: /内容を確認しました/ }).check();
      await expect(dialog.getByRole("button", { name: "移行する" })).toBeEnabled();
      await finishConversion(dialog);

      const accounting = await localUserClient("accounting");
      const { data: links, error: linkError } = await accounting.from("subsidy_item_links")
        .select("transaction_id, allocated_amount").eq("subsidy_item_id", itemId);
      expect(linkError).toBeNull();
      expect(links).toEqual([{ transaction_id: transactionId, allocated_amount: amount }]);
      const { data: item, error: itemError } = await localAdmin().from("subsidy_items")
        .select("ledger_mode").eq("id", itemId).single();
      expect(itemError).toBeNull();
      expect(item?.ledger_mode).toBe("linked");
      // The legacy virtual expense (実経費額) leaves the totals; the 経費申請 is
      // counted once, so a double count is resolved rather than moved.
      const after = await budgetUsage();
      expect(after.expenses - before.expenses).toBe(0 - variant.actualAmount);
      expect(after.pending - before.pending).toBe(0);
    }
  });

  test("lists received, submitted and rejected items as not convertible with their reasons", async ({ page }) => {
    const rows = [
      { name: uniqueDescription("received"), status: "paid" as const, reason: "旧方式で完了したため移行対象外です" },
      { name: uniqueDescription("submitted"), status: "receipt_submitted" as const, reason: "旧方式のまま完了してください" },
      { name: uniqueDescription("rejected"), status: "rejected" as const, reason: "終了した申請は移行対象外です" },
    ] as const;
    for (const row of rows) await seedSubsidyItem(row.name, row.status);
    await page.goto("/subsidies/manage/conversion");
    for (const { name, reason } of rows) {
      const row = page.getByText(name, { exact: false }).locator("../..");
      await expect(row).toHaveCount(1);
      await expect(row.getByText(name, { exact: false })).toBeVisible();
      await expect(row.getByText(reason, { exact: true })).toBeVisible();
    }
  });

  test("shows the reload prompt after a stale preview and does not silently apply it", async ({ page }) => {
    const { id, name } = await approvedItem(true);
    const dialog = await preview(page, name);
    const { error } = await localAdmin().from("subsidy_items").update({ remarks: "concurrent edit" }).eq("id", id);
    expect(error).toBeNull();
    await dialog.getByRole("checkbox", { name: /内容を確認しました/ }).check();
    const actionRequests: Request[] = [];
    const countActions = (request: Request) => {
      if (request.method() === "POST" && request.headers()["next-action"]) actionRequests.push(request);
    };
    page.on("request", countActions);
    try {
      await dialog.getByRole("button", { name: "移行する" }).click();
      await expect(dialog.getByRole("button", { name: "再読み込み" })).toBeVisible();
    } finally {
      page.off("request", countActions);
    }
    expect(actionRequests).toHaveLength(1);
    const { data: item } = await localAdmin().from("subsidy_items").select("ledger_mode").eq("id", id).single();
    expect(item?.ledger_mode).toBe("legacy_virtual");
    const accounting = await localUserClient("accounting");
    const { data: conversions, error: conversionError } = await accounting.from("subsidy_item_conversions")
      .select("id").eq("subsidy_item_id", id);
    expect(conversionError).toBeNull();
    expect(conversions).toHaveLength(0);
  });

  test("redirects Tier 7 from the conversion screen", async ({ browser }) => {
    const context = await browser.newContext({ storageState: authPath("tier7") });
    try {
      const tier7Page = await context.newPage();
      await tier7Page.goto("/subsidies/manage/conversion");
      await expect(tier7Page).toHaveURL(/\/$/);
    } finally {
      await context.close();
    }
  });

  test("hides legacy edit fields for a converted linked item", async ({ page }) => {
    const { name } = await approvedItem(true);
    const dialog = await preview(page, name);
    await finishConversion(dialog);
    await page.goto("/subsidies/manage");
    const row = page.getByRole("row").filter({ hasText: name });
    await row.getByRole("button", { name: "編集" }).click();
    const edit = page.getByRole("dialog", { name: "申請情報の編集" });
    await expect(edit.getByLabel("算定額")).toHaveAttribute("readonly", "");
    await expect(edit.getByLabel("実経費額")).toHaveCount(0);
    await expect(edit.getByLabel("受領日")).toHaveCount(0);
    await expect(edit.getByText("領収書画像", { exact: true })).toHaveCount(0);
  });

  test("keeps the conversion row after an applicant deletes their converted pending item", async ({ browser, page }) => {
    const admin = localAdmin();
    const { error: flagError } = await admin.from("system_config").update({ value: "true" }).eq("key", flagKey);
    if (flagError) throw flagError;
    const name = uniqueDescription("pending deletion");
    const id = await seedSubsidyItem(name, "pending");
    const { error: itemError } = await localAdmin().from("subsidy_items").update({ actual_amount: 0, receipt_url: null }).eq("id", id);
    if (itemError) throw itemError;
    const dialog = await preview(page, name);
    await finishConversion(dialog);

    const context = await browser.newContext({ storageState: authPath("memberA") });
    try {
      const applicant = await context.newPage();
      await applicant.goto("/subsidies");
      const row = applicant.getByRole("row").filter({ hasText: name });
      await row.getByRole("button", { name: "メニューを開く" }).click();
      await applicant.getByRole("menuitem", { name: "削除", exact: true }).click();
      const confirmation = applicant.getByRole("alertdialog", { name: "申請の削除" });
      await confirmation.getByRole("button", { name: "削除", exact: true }).click();
      await expect(row).toHaveCount(0);
    } finally {
      await context.close();
    }
    const accounting = await localUserClient("accounting");
    const { data: conversion, error } = await accounting.from("subsidy_item_conversions").select("subsidy_item_id").eq("subsidy_item_id", id).single();
    expect(error).toBeNull();
    expect(conversion?.subsidy_item_id).toBe(id);
  });
});

test.describe("申請者のアクセス", () => {
  test.use({ storageState: authPath("memberA") });
  test("rejects access to conversion management", async ({ page }) => {
    await page.goto("/subsidies/manage/conversion");
    await expect(page).toHaveURL(/\/$/);
  });
});
