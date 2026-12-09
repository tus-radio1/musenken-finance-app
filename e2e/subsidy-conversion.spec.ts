import { expect, test, type Page } from "@playwright/test";
import { authPath, localAdmin, localUserClient, seedSubsidyItem, uniqueDescription } from "./support";

const flagKey = "subsidy_linked_ledger_enabled";

async function preview(page: Page, name: string) {
  await page.goto("/subsidies/manage/conversion");
  await page.getByText(name, { exact: false }).locator("../..").getByRole("button", { name: "プレビュー" }).click();
  const dialog = page.getByRole("dialog");
  await dialog.getByRole("button", { name: "影響を確認する" }).click();
  await expect(dialog.getByText("移行は取り消せません", { exact: true })).toBeVisible();
  return dialog;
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
    const admin = localAdmin();
    const { error: flagError } = await admin.from("system_config").update({ value: String(enabled) }).eq("key", flagKey);
    if (flagError) throw flagError;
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
    await expect(dialog.getByText("新しい管理方式が有効になってから移行できます").first()).toBeVisible();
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
});

test.describe("申請者のアクセス", () => {
  test.use({ storageState: authPath("memberA") });
  test("rejects access to conversion management", async ({ page }) => {
    await page.goto("/subsidies/manage/conversion");
    await expect(page).toHaveURL(/\/$/);
  });
});
