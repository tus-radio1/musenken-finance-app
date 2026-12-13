import { randomUUID } from "node:crypto";
import { test, expect } from "@playwright/test";
import {
  authPath, groups, localAdmin, openLedger, seedExpense, setupMetadata,
  transactionRow, uniqueDescription,
} from "./support";

for (const role of ["accounting", "admin"] as const) {
  test.describe(`${role} approval`, () => {
    test.use({ storageState: authPath(role) });

    test("approves another member's expense and persists it in the ledger", async ({ page }) => {
      const description = uniqueDescription(`${role} approval`);
      const id = await seedExpense("memberA", description);
      await openLedger(page, groups.team.name);
      const row = transactionRow(page, description);
      await expect(row).toBeVisible();
      const approve = row.getByRole("button", { name: "承認する", exact: true });
      await expect(approve).toBeVisible();
      await approve.click();
      await page.getByRole("alertdialog").getByRole("button", { name: "承認する", exact: true }).click();
      await expect(page.getByText("承認しました", { exact: true })).toBeVisible();
      await expect(page.getByRole("alertdialog")).toBeHidden();
      await expect(row).toContainText("承認済");
      await page.reload();
      await openLedger(page, groups.team.name);
      await expect(transactionRow(page, description)).toContainText("承認済");
      const { data, error } = await localAdmin().from("transactions")
        .select("approval_status, approved_by").eq("id", id).single();
      expect(error).toBeNull();
      expect(data).toEqual({ approval_status: "approved", approved_by: (await setupMetadata()).userIds[role] });
    });

    test("requires a reason to reject and shows it to the applicant", async ({ page, browser }) => {
      const description = uniqueDescription(`${role} rejection`);
      const reason = `領収書の宛名が違います\n再発行してください ${randomUUID()}`;
      const id = await seedExpense("memberA", description);
      await openLedger(page, groups.team.name);
      const row = transactionRow(page, description);
      await expect(row).toBeVisible();
      await row.getByRole("button", { name: "却下する", exact: true }).click();

      const dialog = page.getByRole("alertdialog");
      const confirm = dialog.getByRole("button", { name: "却下する", exact: true });
      const reasonInput = dialog.getByLabel("却下理由（必須）");
      await expect(confirm).toBeDisabled();
      await reasonInput.fill("   ");
      await expect(confirm).toBeDisabled();
      // The textarea caps input at 500 characters, so a longer value is cut off.
      await reasonInput.fill("あ".repeat(501));
      await expect(reasonInput).toHaveValue("あ".repeat(500));

      await reasonInput.fill(reason);
      await expect(confirm).toBeEnabled();
      await confirm.click();
      await expect(page.getByText("却下しました", { exact: true })).toBeVisible();
      await expect(dialog).toBeHidden();
      await expect(row).toContainText("却下");
      await expect(row).toContainText(reason.split("\n")[0]);

      const { data, error } = await localAdmin().from("transactions")
        .select("approval_status, rejected_reason").eq("id", id).single();
      expect(error).toBeNull();
      expect(data).toEqual({ approval_status: "rejected", rejected_reason: reason });

      // The applicant sees the reason in their own application list.
      const applicant = await browser.newContext({ storageState: authPath("memberA") });
      try {
        const applicantPage = await applicant.newPage();
        await applicantPage.goto("/applications");
        const applicantRow = transactionRow(applicantPage, description);
        await expect(applicantRow).toBeVisible();
        await expect(applicantRow).toContainText("却下理由");
        await expect(applicantRow).toContainText(reason.split("\n")[0]);
        await expect(applicantRow).toContainText("再発行してください");
      } finally {
        await applicant.close();
      }
    });

    test("has no normal approval button on their own pending expense", async ({ page }) => {
      const description = uniqueDescription(`${role} own expense`);
      await seedExpense(role, description);
      await openLedger(page, groups.team.name);
      const row = transactionRow(page, description);
      await expect(row).toBeVisible();
      await expect(row).toContainText("受付中");
      await expect(row.getByRole("button", { name: "承認する", exact: true })).toHaveCount(0);
      await expect(row.getByRole("button", { name: "却下する", exact: true })).toHaveCount(0);
    });
  });
}

test.describe("leader permissions", () => {
  test.use({ storageState: authPath("leader") });

  test("leader cannot approve or edit another member's pending expense", async ({ page }) => {
    const description = uniqueDescription("leader boundary");
    await seedExpense("memberA", description);
    await openLedger(page, groups.team.name);
    const row = transactionRow(page, description);
    await expect(row).toBeVisible();
    await expect(row).toContainText("受付中");
    await expect(row.getByRole("button", { name: "承認する", exact: true })).toHaveCount(0);
    await expect(row.getByRole("button", { name: "メニューを開く", exact: true })).toHaveCount(0);
  });
});

test.describe("president permissions", () => {
  test.use({ storageState: authPath("president") });

  test("部長 can read the club ledger without write controls", async ({ page }) => {
    const description = uniqueDescription("club read only");
    await seedExpense("admin", description, (await setupMetadata()).clubGroupId);
    await openLedger(page, "部全体");
    const row = transactionRow(page, description);
    await expect(row).toBeVisible();
    await expect(row).toContainText("受付中");
    await expect(row.getByRole("button", { name: "承認する", exact: true })).toHaveCount(0);
    await expect(row.getByRole("button", { name: "メニューを開く", exact: true })).toHaveCount(0);
    await expect(page.getByRole("main").getByRole("button", { name: /新規申請|新規取引|資金移動|振替|財布.*(追加|編集|管理)/ })).toHaveCount(0);
    // The application form must also exclude the read-only club group.
    await page.goto("/applications");
    await page.getByRole("button", { name: "＋ 新規申請", exact: true }).filter({ visible: true }).click();
    await page.getByRole("dialog").getByRole("combobox", { name: "会計グループ", exact: true }).click();
    await expect(page.getByRole("option", { name: "部全体", exact: true })).toHaveCount(0);
  });
});

test.describe("other member permissions", () => {
  test.use({ storageState: authPath("memberB") });

  for (const group of [groups.team, groups.open]) {
    test(`member B sees member A's ${group.type} row without edit or delete controls`, async ({ page }) => {
      const description = uniqueDescription(`${group.type} other member`);
      await seedExpense("memberA", description, group.id);
      await openLedger(page, group.name);
      const row = transactionRow(page, description);
      // Require the actual row, so missing data cannot make negative checks pass.
      await expect(row).toBeVisible();
      await expect(row).toContainText("受付中");
      await expect(row.getByRole("button", { name: "メニューを開く", exact: true })).toHaveCount(0);
      await expect(row.getByRole("button", { name: "承認する", exact: true })).toHaveCount(0);
      await expect(row.getByRole("menuitem", { name: /編集|削除/ })).toHaveCount(0);
    });
  }
});

test.describe("general member visibility", () => {
  test.use({ storageState: authPath("general") });

  test("reads an open group row and cannot select the restricted group", async ({ page }) => {
    const description = "E2E General Open Visibility";
    await openLedger(page, groups.open.name);
    const row = transactionRow(page, description);
    await expect(row).toBeVisible();
    await expect(row).toContainText("処理済(確定)");
    await expect(row.getByRole("button", { name: "メニューを開く", exact: true })).toHaveCount(0);

    await page.goto("/ledger");
    await page.getByRole("combobox", { name: "会計グループ", exact: true }).click();
    await expect(page.getByRole("option", { name: groups.team.name, exact: true })).toHaveCount(0);
  });
});

test.describe("Tier 7 visibility", () => {
  test.use({ storageState: authPath("tier7") });

  test("reads own history and receipt while restricted pages and writes stay unavailable", async ({ page }) => {
    const description = "E2E Tier 7 Own History";
    await page.goto("/applications");
    const ownRow = transactionRow(page, description);
    await expect(ownRow).toBeVisible();
    await expect(ownRow.getByRole("link", { name: "表示", exact: true })).toBeVisible();
    await expect(page.getByRole("button", { name: "＋ 新規申請", exact: true })).toHaveCount(0);
    await expect(ownRow.getByRole("button", { name: "メニューを開く", exact: true })).toHaveCount(0);

    const ownReceipt = `${(await setupMetadata()).userIds.tier7}/tier7-own.png`;
    const ownResponse = await page.request.get(
      `/api/receipts?path=${encodeURIComponent(ownReceipt)}`,
      { maxRedirects: 0 },
    );
    expect(ownResponse.status()).toBe(302);
    expect(ownResponse.headers()["cache-control"]).toBe("private, no-store");
    expect(ownResponse.headers()["referrer-policy"]).toBe("no-referrer");

    const otherReceipt = `${(await setupMetadata()).userIds.memberA}/other-user.png`;
    const otherResponse = await page.request.get(
      `/api/receipts?path=${encodeURIComponent(otherReceipt)}`,
      { maxRedirects: 0 },
    );
    expect(otherResponse.status()).toBe(404);

    for (const path of ["/ledger", "/members", "/budget", "/members/manage", "/subsidies/manage"]) {
      await page.goto(path);
      await expect(page).toHaveURL(/\/$/);
    }
  });
});

test.describe("Tier 7 combined with admin", () => {
  test.use({ storageState: authPath("tier7Admin") });

  test("keeps only own read access despite the admin assignment", async ({ page }) => {
    await page.goto("/applications");
    await expect(transactionRow(page, "E2E Tier 7 Combined Own History")).toBeVisible();
    await expect(transactionRow(page, "E2E Other User Receipt")).toHaveCount(0);
    await expect(page.getByRole("button", { name: "＋ 新規申請", exact: true })).toHaveCount(0);
    await page.goto("/ledger");
    await expect(page).toHaveURL(/\/$/);
  });
});

test.describe("former group member history", () => {
  test.use({ storageState: authPath("former") });

  test("reads own historical rows and receipt after losing group membership", async ({ page }) => {
    await page.goto("/applications");
    const ownRow = transactionRow(page, "E2E Former Own History");
    await expect(ownRow).toBeVisible();
    await expect(ownRow.getByRole("link", { name: "表示", exact: true })).toBeVisible();
    const path = `${(await setupMetadata()).userIds.former}/former-history.png`;
    const response = await page.request.get(
      `/api/receipts?path=${encodeURIComponent(path)}`,
      { maxRedirects: 0 },
    );
    expect(response.status()).toBe(302);
  });
});
