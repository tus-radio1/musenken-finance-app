import { test, expect, type Page } from "@playwright/test";
import {
  authPath, localAdmin, openLedger, setupMetadata, transactionRow, uniqueDescription,
} from "./support";

type Wallets = { from: { id: string; name: string }; to: { id: string; name: string } };

async function activeWallets(): Promise<Wallets> {
  const metadata = await setupMetadata();
  const { data, error } = await localAdmin().from("financial_accounts")
    .select("id, name").eq("is_active", true).order("display_order");
  expect(error).toBeNull();
  const from = data!.find((wallet) => wallet.id === metadata.financialAccountId)!;
  const to = data!.find((wallet) => wallet.id !== from.id)!;
  expect(to).toBeTruthy();
  return { from, to };
}

// Setup goes through the same RPC the app uses; the service role has no JWT,
// so the legs are attributed to the 会計 system user like any other transfer.
async function seedTransfer(description: string, amount: number): Promise<Wallets> {
  const metadata = await setupMetadata();
  const wallets = await activeWallets();
  const { error } = await localAdmin().rpc("create_transfer", {
    p_date: metadata.date,
    p_amount: amount,
    p_from_account_id: wallets.from.id,
    p_to_account_id: wallets.to.id,
    p_description: description,
  });
  expect(error).toBeNull();
  return wallets;
}

async function readLegs(description: string) {
  const { data, error } = await localAdmin().from("transactions")
    .select("amount, financial_account_id, description, approval_status, created_by, approved_by, version, transfer_id")
    .eq("description", description).order("amount");
  expect(error).toBeNull();
  return data!;
}

async function accountingUserId(): Promise<string> {
  const { data, error } = await localAdmin().from("system_config")
    .select("value").eq("key", "accounting_user_id").single();
  expect(error).toBeNull();
  return data!.value;
}

async function openAuditEntries(page: Page, operation: "UPDATE" | "DELETE", description: string) {
  await page.getByRole("link", { name: "変更履歴", exact: true }).click();
  await expect(page.getByRole("heading", { name: "変更履歴", exact: true })).toBeVisible();
  await page.getByLabel("対象", { exact: true }).selectOption("transactions");
  await page.getByLabel("操作", { exact: true }).selectOption(operation);
  await page.getByRole("combobox", { name: "変更者", exact: true }).click();
  await page.getByPlaceholder("名前で検索").fill("E2E Accounting");
  await page.getByRole("option", { name: "E2E Accounting", exact: true }).click();
  await page.getByRole("button", { name: "絞り込む", exact: true }).click();
  return page.getByRole("list", { name: "変更履歴一覧" }).getByRole("listitem").filter({ hasText: description });
}

test.describe("accounting edits and deletes a transfer", () => {
  test.use({ storageState: authPath("accounting") });

  test("edits both legs from the three-dot menu and audits two updates", async ({ page }) => {
    const description = uniqueDescription("edit transfer");
    const edited = `${description} edited`;
    const wallets = await seedTransfer(description, 400);
    const acct = await accountingUserId();
    const before = await readLegs(description);

    await openLedger(page, "部全体");
    const rows = transactionRow(page, description);
    await expect(rows).toHaveCount(2);
    for (const row of await rows.all()) {
      await expect(row).toContainText("処理済");
      const cells = await row.getByRole("cell").allTextContents();
      expect(cells[1].trim()).toBe("会計");
      expect(cells[cells.length - 2].trim()).toBe("会計");
    }

    // Either leg opens the same two-leg edit.
    await rows.first().getByRole("button", { name: "メニューを開く", exact: true }).click();
    await page.getByRole("menuitem", { name: "編集", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "資金移動の編集" });
    await expect(dialog.getByLabel("金額 (円)", { exact: true })).toHaveValue("400");
    await dialog.getByLabel("金額 (円)", { exact: true }).fill("654");
    await dialog.getByLabel("摘要", { exact: true }).fill(edited);
    await dialog.getByLabel("備考 (任意)", { exact: true }).fill("E2E note");
    // Swap the wallets: the duplicate is only validated on submit.
    await dialog.getByRole("combobox", { name: "移動元財布" }).click();
    await page.getByRole("option", { name: wallets.to.name, exact: true }).click();
    await dialog.getByRole("combobox", { name: "移動先財布" }).click();
    await page.getByRole("option", { name: wallets.from.name, exact: true }).click();
    await dialog.getByRole("button", { name: "資金移動を更新", exact: true }).click();
    await expect(dialog).toBeHidden();

    const editedRows = transactionRow(page, edited);
    await expect(editedRows).toHaveCount(2);
    await expect(transactionRow(page, description).filter({ hasNotText: "edited" })).toHaveCount(0);

    const after = await readLegs(edited);
    expect(after.map((leg) => leg.amount)).toEqual([-654, 654]);
    expect(after[0].financial_account_id).toBe(wallets.to.id);
    expect(after[1].financial_account_id).toBe(wallets.from.id);
    expect(new Set(after.map((leg) => leg.transfer_id))).toEqual(new Set([before[0].transfer_id]));
    for (const leg of after) {
      expect(leg).toMatchObject({ approval_status: "approved", created_by: acct, approved_by: acct });
    }
    expect(after.every((leg) => before.every((old) => leg.version > old.version))).toBe(true);

    const entries = await openAuditEntries(page, "UPDATE", edited);
    await expect(entries).toHaveCount(2);
    for (const entry of await entries.all()) {
      await expect(entry).toContainText("更新");
      await expect(entry).toContainText("E2E Accounting");
    }
  });

  test("deletes both legs after confirmation and audits two deletions", async ({ page }) => {
    const description = uniqueDescription("delete transfer");
    await seedTransfer(description, 250);

    await openLedger(page, "部全体");
    const rows = transactionRow(page, description);
    await expect(rows).toHaveCount(2);
    await rows.last().getByRole("button", { name: "メニューを開く", exact: true }).click();
    await page.getByRole("menuitem", { name: "削除", exact: true }).click();
    const dialog = page.getByRole("alertdialog", { name: "資金移動の削除" });
    await expect(dialog).toContainText("2件をまとめて削除します");
    await dialog.getByRole("button", { name: "削除", exact: true }).click();
    await expect(dialog).toBeHidden();
    await expect(rows).toHaveCount(0);
    expect(await readLegs(description)).toHaveLength(0);

    const entries = await openAuditEntries(page, "DELETE", description);
    await expect(entries).toHaveCount(2);
    for (const entry of await entries.all()) {
      await expect(entry).toContainText("削除");
      await expect(entry).toContainText("E2E Accounting");
    }
  });

  test("runs the same edit flow from the mobile cards", async ({ page }) => {
    const description = uniqueDescription("mobile transfer");
    await seedTransfer(description, 120);
    await page.setViewportSize({ width: 390, height: 844 });

    await openLedger(page, "部全体");
    const cards = page.locator(".xl\\:hidden .rounded-lg.border").filter({ hasText: description });
    await expect(cards).toHaveCount(2);
    const card = cards.first();
    await expect(card).toContainText("処理済");
    await card.getByRole("button", { name: "詳細" }).click();
    await card.getByRole("button", { name: "メニューを開く", exact: true }).click();
    await page.getByRole("menuitem", { name: "編集", exact: true }).click();
    const dialog = page.getByRole("dialog", { name: "資金移動の編集" });
    await dialog.getByLabel("金額 (円)", { exact: true }).fill("333");
    await dialog.getByRole("button", { name: "資金移動を更新", exact: true }).click();
    await expect(dialog).toBeHidden();

    await expect.poll(async () => (await readLegs(description)).map((leg) => leg.amount)).toEqual([-333, 333]);
  });
});

test.describe("president transfer boundary", () => {
  test.use({ storageState: authPath("president") });

  test("部長 sees transfers as 処理済 without the row menu", async ({ page }) => {
    const description = uniqueDescription("readonly transfer");
    await seedTransfer(description, 90);

    await openLedger(page, "部全体");
    const rows = transactionRow(page, description);
    await expect(rows).toHaveCount(2);
    for (const row of await rows.all()) {
      await expect(row).toContainText("処理済");
      await expect(row.getByRole("button", { name: "メニューを開く", exact: true })).toHaveCount(0);
    }
  });
});
