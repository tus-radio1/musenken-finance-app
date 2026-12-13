import { randomUUID } from "node:crypto";
import { test, expect, type Locator, type Page } from "@playwright/test";
import {
  authPath,
  groups,
  localAdmin,
  seedExpense,
  setupMetadata,
  transactionRow,
  uniqueDescription,
} from "./support";

// Open /applications filtered to this test's unique description, so the row is found
// by search and never by its position on page 1 (the list is paginated and the
// shared DB accumulates rows from other specs).
async function gotoApplicationsFor(page: Page, description: string): Promise<void> {
  await page.goto(`/applications?q=${encodeURIComponent(description)}`);
}

// Open the team ledger filtered to this test's unique description (the same ?q= search
// the filter specs use). The ledger is not paginated, so this is not about position: the
// filter only renders the row under test instead of every row the shared database has
// accumulated, which makes the page lighter. It does not by itself rule out slow approvals.
async function openTeamLedgerFor(page: Page, description: string): Promise<void> {
  await page.goto(`/ledger?group=${groups.team.id}&q=${encodeURIComponent(description)}`);
  await expect(page.getByRole("heading", { level: 1 })).toContainText(groups.team.name);
}

async function recordContainer(page: Page, description: string): Promise<Locator> {
  const row = transactionRow(page, description).first();
  const card = page.locator("div.border.rounded-lg")
    .filter({ hasText: description })
    .filter({ visible: true })
    .first();
  await expect.poll(
    async () => (await row.isVisible()) || (await card.isVisible()),
    { timeout: 10_000 },
  ).toBe(true);
  return (await row.isVisible()) ? row : card;
}

async function openEdit(page: Page, description: string): Promise<Locator> {
  const record = await recordContainer(page, description);
  if (!(await record.getByRole("button", { name: "メニューを開く", exact: true }).isVisible())) {
    await record.getByRole("button", { name: "詳細", exact: true }).click();
  }
  await record.getByRole("button", { name: "メニューを開く", exact: true }).click();
  await page.getByRole("menuitem", { name: "編集", exact: true }).click();
  return page.getByRole("dialog", { name: "取引の編集" });
}

async function chooseWallet(page: Page, dialog: Locator, name: string): Promise<void> {
  await dialog.getByRole("combobox", { name: "財布", exact: true }).click();
  await page.getByRole("option", { name, exact: true }).click();
}

async function submitTransactionForm(dialog: Locator, description: string): Promise<void> {
  const metadata = await setupMetadata();
  await dialog.getByLabel("日付", { exact: true }).fill(metadata.date.replaceAll("-", "/"));
  await dialog.getByLabel("金額 (円)", { exact: true }).fill("1234");
  await dialog.getByRole("combobox", { name: "会計グループ", exact: true }).click();
  await dialog.page().getByRole("option", { name: groups.team.name, exact: true }).click();
  await dialog.getByLabel("概要", { exact: true }).fill(description);
}

test.describe("accountant wallet selection", () => {
  test.use({ storageState: authPath("accounting") });

  test("registers and edits a bank-wallet transaction", async ({ page }) => {
    const description = uniqueDescription("accountant wallet create edit");
    const admin = localAdmin();
    const { data: bank, error: bankError } = await admin
      .from("financial_accounts")
      .select("id")
      .eq("type", "bank")
      .eq("is_active", true)
      .order("display_order", { ascending: true })
      .limit(1)
      .single();
    expect(bankError).toBeNull();
    const metadata = await setupMetadata();

    await page.goto("/applications");
    await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
    const createDialog = page.getByRole("dialog", { name: "新規取引の登録" });
    await submitTransactionForm(createDialog, description);
    await chooseWallet(page, createDialog, "銀行口座");
    await createDialog.getByRole("button", { name: "登録する", exact: true }).click();
    await expect(createDialog).toBeHidden();

    const { data: created, error: createFetchError } = await admin.from("transactions")
      .select("id, financial_account_id")
      .eq("created_by", metadata.userIds.accounting)
      .eq("description", description)
      .single();
    expect(createFetchError).toBeNull();
    expect(created?.financial_account_id).toBe(bank?.id);

    await gotoApplicationsFor(page, description);
    const row = await recordContainer(page, description);
    if (!(await row.getByRole("button", { name: "メニューを開く", exact: true }).isVisible())) {
      await row.getByRole("button", { name: "詳細", exact: true }).click();
    }
    await row.getByRole("button", { name: "メニューを開く", exact: true }).click();
    await page.getByRole("menuitem", { name: "編集", exact: true }).click();
    const editDialog = page.getByRole("dialog", { name: "取引の編集" });
    await expect(editDialog.getByRole("combobox", { name: "財布", exact: true })).toBeVisible();
    await expect(editDialog.getByRole("combobox", { name: "財布", exact: true }))
      .toHaveText("銀行口座");
    await chooseWallet(page, editDialog, "金庫");
    await editDialog.getByRole("button", { name: "登録する", exact: true }).click();
    await expect(editDialog).toBeHidden();

    const { data, error } = await admin.from("transactions")
      .select("financial_account_id")
      .eq("created_by", metadata.userIds.accounting)
      .eq("description", description)
      .single();
    expect(error).toBeNull();
    expect(data?.financial_account_id).toBe(metadata.financialAccountId);
    expect(bank?.id).not.toBe(metadata.financialAccountId);
  });
});

test.describe("admin approval wallet correction", () => {
  test.use({ storageState: authPath("admin") });

  test("approves with a wallet correction in the same decision", async ({ page }) => {
    const description = uniqueDescription("admin approval wallet");
    const id = await seedExpense("memberA", description);
    const metadata = await setupMetadata();
    const admin = localAdmin();
    const { data: bank } = await admin.from("financial_accounts")
      .select("id").eq("type", "bank").eq("is_active", true)
      .order("display_order", { ascending: true }).limit(1).single();

    await openTeamLedgerFor(page, description);
    const record = await recordContainer(page, description);
    await record.getByRole("button", { name: "承認する", exact: true }).click();
    const dialog = page.getByRole("alertdialog");
    await chooseWallet(page, dialog, "銀行口座");
    await dialog.getByRole("button", { name: "承認する", exact: true }).click();
    await expect(page.getByText("承認しました", { exact: true })).toBeVisible();
    await expect(dialog).toBeHidden();
    await expect(record).toContainText("承認済");

    const { data, error } = await admin.from("transactions")
      .select("approval_status, approved_by, financial_account_id")
      .eq("id", id).single();
    expect(error).toBeNull();
    expect(data).toEqual({
      approval_status: "approved",
      approved_by: metadata.userIds.admin,
      financial_account_id: bank?.id,
    });
  });

  test("cancel approval leaves status and wallet unchanged", async ({ page }) => {
    const description = uniqueDescription("cancel approval wallet");
    const id = await seedExpense("memberA", description);
    const metadata = await setupMetadata();

    await openTeamLedgerFor(page, description);
    const record = await recordContainer(page, description);
    await record.getByRole("button", { name: "承認する", exact: true }).click();
    const dialog = page.getByRole("alertdialog");
    await chooseWallet(page, dialog, "銀行口座");
    await dialog.getByRole("button", { name: "キャンセル", exact: true }).click();
    await expect(dialog).toBeHidden();

    const { data, error } = await localAdmin().from("transactions")
      .select("approval_status, financial_account_id").eq("id", id).single();
    expect(error).toBeNull();
    expect(data).toEqual({ approval_status: "pending", financial_account_id: metadata.financialAccountId });
  });

  test("requires an active replacement for an inactive stored wallet", async ({ page }) => {
    const description = uniqueDescription("inactive approval wallet");
    const id = await seedExpense("memberA", description);
    const metadata = await setupMetadata();
    const admin = localAdmin();
    const inactiveWalletId = randomUUID();
    const { error: walletError } = await admin.from("financial_accounts").insert({
      id: inactiveWalletId,
      name: `E2E inactive ${inactiveWalletId}`,
      type: "other",
      is_active: false,
    });
    expect(walletError).toBeNull();
    const { error: txError } = await admin.from("transactions")
      .update({ financial_account_id: inactiveWalletId }).eq("id", id);
    expect(txError).toBeNull();

    await openTeamLedgerFor(page, description);
    const record = await recordContainer(page, description);
    await record.getByRole("button", { name: "承認する", exact: true }).click();
    const dialog = page.getByRole("alertdialog");
    const approve = dialog.getByRole("button", { name: "承認する", exact: true });
    await expect(approve).toBeDisabled();
    await chooseWallet(page, dialog, "金庫");
    await expect(approve).toBeEnabled();
    await approve.click();
    await expect(page.getByText("承認しました", { exact: true })).toBeVisible();
    await expect(dialog).toBeHidden();
    await expect(record).toContainText("承認済");

    const { data, error } = await admin.from("transactions")
      .select("approval_status, financial_account_id").eq("id", id).single();
    expect(error).toBeNull();
    expect(data).toMatchObject({ approval_status: "approved", financial_account_id: metadata.financialAccountId });
    expect(data?.financial_account_id).not.toBe(inactiveWalletId);
  });
});

test.describe("applicant wallet preservation", () => {
  test.use({ storageState: authPath("memberA") });

  test("shows no wallet selector and preserves the accounting correction on edit", async ({ page }) => {
    const description = uniqueDescription("applicant preserves corrected wallet");
    const id = await seedExpense("memberA", description);
    const admin = localAdmin();
    const { data: bank } = await admin.from("financial_accounts")
      .select("id").eq("type", "bank").eq("is_active", true)
      .order("display_order", { ascending: true }).limit(1).single();
    const { error } = await admin.from("transactions")
      .update({ financial_account_id: bank!.id }).eq("id", id);
    expect(error).toBeNull();

    await gotoApplicationsFor(page, description);
    const editDialog = await openEdit(page, description);
    await expect(editDialog.getByRole("combobox", { name: "財布", exact: true })).toHaveCount(0);
    await editDialog.getByRole("button", { name: "登録する", exact: true }).click();
    await expect(editDialog).toBeHidden();

    const { data: saved, error: fetchError } = await admin.from("transactions")
      .select("financial_account_id").eq("id", id).single();
    expect(fetchError).toBeNull();
    expect(saved?.financial_account_id).toBe(bank?.id);
  });
});
