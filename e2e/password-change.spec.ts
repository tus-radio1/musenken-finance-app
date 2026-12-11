import { randomBytes, randomInt } from "node:crypto";
import { test, expect, type Browser, type BrowserContext, type Page } from "@playwright/test";
import { authPath, localAdmin, localAnon, setupMetadata, uniqueDescription } from "./support";

const EXPIRED_MESSAGE =
  "初期パスワードの有効期限が切れています。部員管理の権限者にパスワードの再発行を依頼してください。";
const FUTURE = "2999-01-01T00:00:00.000Z";
const PAST = "2000-01-01T00:00:00.000Z";

type Throwaway = { userId: string; studentNumber: string; name: string; password: string };

// A fresh documentation-range IP per context keeps login/reset rate limits isolated.
function randomClientIp(): string {
  return `2001:db8:${randomBytes(10).toString("hex").match(/.{4}/g)!.join(":")}:1`;
}

async function createThrowaway(appMetadata: Record<string, unknown>): Promise<Throwaway> {
  const admin = localAdmin();
  const studentNumber = String(randomInt(9600000, 9700000));
  const name = uniqueDescription("Password member");
  const password = `Aa1${randomBytes(18).toString("base64url")}`;
  const { data, error } = await admin.auth.admin.createUser({
    email: `${studentNumber}@ed.tus.ac.jp`, password, email_confirm: true,
    user_metadata: { student_number: studentNumber },
    app_metadata: { e2e_throwaway: true, ...appMetadata },
  });
  if (error) throw error;
  const { error: profileError } = await admin.from("profiles").upsert({
    id: data.user.id, name, student_number: studentNumber, grade: 1, deleted_at: null,
  });
  if (profileError) throw profileError;
  return { userId: data.user.id, studentNumber, name, password };
}

// Same policy as member-soft-delete.spec.ts: never delete, only stop the fixture.
async function retireThrowaway(userId: string): Promise<void> {
  const admin = localAdmin();
  const banned = await admin.auth.admin.updateUserById(userId, { ban_duration: "876000h" });
  if (banned.error) throw banned.error;
  const marked = await admin.from("profiles").update({ deleted_at: new Date().toISOString() })
    .eq("id", userId).is("deleted_at", null);
  if (marked.error) throw marked.error;
}

async function anonymousContext(browser: Browser): Promise<BrowserContext> {
  return browser.newContext({
    storageState: { cookies: [], origins: [] },
    extraHTTPHeaders: { "x-forwarded-for": randomClientIp() },
  });
}

async function login(page: Page, studentNumber: string, password: string): Promise<void> {
  await page.goto("/login");
  await page.getByLabel("学籍番号（7桁）").fill(studentNumber);
  await page.getByLabel("パスワード", { exact: true }).fill(password);
  await page.getByRole("button", { name: "ログイン", exact: true }).click();
}

test("a flagged member is confined to /settings until the password is changed", async ({ browser }) => {
  const member = await createThrowaway({ must_change_password: true, temp_password_expires_at: FUTURE });
  const context = await anonymousContext(browser);
  try {
    const page = await context.newPage();
    await login(page, member.studentNumber, member.password);
    await expect(page).toHaveURL("/settings");
    await expect(page.getByText("パスワードの変更が必要です", { exact: true })).toBeVisible();

    // Use an independent anon-key client to prove the issued JWT cannot read
    // protected tables or bypass the gate through a SECURITY DEFINER RPC.
    const direct = localAnon();
    const { error: directSignInError } = await direct.auth.signInWithPassword({
      email: `${member.studentNumber}@ed.tus.ac.jp`,
      password: member.password,
    });
    if (directSignInError) throw directSignInError;
    const profileResult = await direct.from("profiles").select("id").eq("id", member.userId);
    expect(profileResult.error).toBeNull();
    expect(profileResult.data).toEqual([]);
    const metadata = await setupMetadata();
    const budgetUsage = await direct.rpc("get_budget_usage", {
      p_fiscal_year_id: metadata.fiscalYear,
    });
    expect(budgetUsage.error?.code).toBe("42501");
    expect(budgetUsage.error?.message).toBe("Password change required");

    await page.goto("/applications");
    await expect(page).toHaveURL("/settings");

    const newPassword = `Bb2${randomBytes(18).toString("base64url")}`;
    await page.getByLabel("新しいパスワード", { exact: true }).fill(newPassword);
    await page.getByLabel("新しいパスワード（確認）").fill(newPassword);
    await page.getByRole("button", { name: "パスワードを更新", exact: true }).click();
    await expect(page).toHaveURL("/");
    await expect(page.getByRole("main")).toBeVisible();

    await page.goto("/applications");
    await expect(page).toHaveURL("/applications");
    const { data, error } = await localAdmin().auth.admin.getUserById(member.userId);
    if (error) throw error;
    expect(data.user.app_metadata.must_change_password).toBeUndefined();
    expect(data.user.app_metadata.temp_password_expires_at).toBeUndefined();
  } finally {
    await context.close();
    await retireThrowaway(member.userId);
  }
});

test("a password-change-required Tier 7 account keeps the gate before its read-only access", async ({ browser }) => {
  const member = await createThrowaway({ must_change_password: true, temp_password_expires_at: FUTURE });
  const admin = localAdmin();
  const { error: assignmentError } = await admin.from("user_roles").insert({
    user_id: member.userId,
    role_id: (await setupMetadata()).provisionalRoleId,
  });
  if (assignmentError) throw assignmentError;
  const context = await anonymousContext(browser);
  try {
    const page = await context.newPage();
    await login(page, member.studentNumber, member.password);
    await expect(page).toHaveURL("/settings");
    await page.goto("/applications");
    await expect(page).toHaveURL("/settings");

    const newPassword = `Cc3${randomBytes(18).toString("base64url")}`;
    await page.getByLabel("新しいパスワード", { exact: true }).fill(newPassword);
    await page.getByLabel("新しいパスワード（確認）").fill(newPassword);
    await page.getByRole("button", { name: "パスワードを更新", exact: true }).click();
    await expect(page).toHaveURL("/");
    await page.goto("/applications");
    await expect(page).toHaveURL("/applications");
    await expect(page.getByRole("button", { name: "＋ 新規申請", exact: true })).toHaveCount(0);
    await page.goto("/ledger");
    await expect(page).toHaveURL(/\/$/);
  } finally {
    await context.close();
    await admin.from("user_roles").delete().eq("user_id", member.userId);
    await retireThrowaway(member.userId);
  }
});

test("an expired temporary password cannot log in and an expiring session is signed out", async ({ browser }) => {
  const member = await createThrowaway({ must_change_password: true, temp_password_expires_at: PAST });
  const context = await anonymousContext(browser);
  try {
    const page = await context.newPage();
    await login(page, member.studentNumber, member.password);
    await expect(page.getByText(EXPIRED_MESSAGE, { exact: true })).toBeVisible();
    await expect(page).toHaveURL("/login");

    // The deadline passes while the member is signed in: the next request signs out.
    const admin = localAdmin();
    const extended = await admin.auth.admin.updateUserById(member.userId, {
      app_metadata: { temp_password_expires_at: FUTURE },
    });
    if (extended.error) throw extended.error;
    await login(page, member.studentNumber, member.password);
    await expect(page).toHaveURL("/settings");
    const expired = await admin.auth.admin.updateUserById(member.userId, {
      app_metadata: { temp_password_expires_at: PAST },
    });
    if (expired.error) throw expired.error;
    // A sibling request can observe signOut and overwrite its expiry redirect.
    await Promise.all(Array.from({ length: 4 }, () => page.evaluate(async () => {
      const response = await fetch("/settings");
      return response.status;
    })));
    await page.reload();
    await expect(page).toHaveURL("/login?reason=temp_password_expired");
    await expect(page.getByRole("alert").filter({ hasText: EXPIRED_MESSAGE })).toBeVisible();
    await page.goto("/");
    await expect(page).toHaveURL("/login?reason=temp_password_expired");
    await expect(page.getByRole("alert").filter({ hasText: EXPIRED_MESSAGE })).toBeVisible();
  } finally {
    await context.close();
    await retireThrowaway(member.userId);
  }
});

test.describe("admin password reset", () => {
  test.use({ storageState: authPath("admin") });

  test("shows the new password until closed, revokes sessions and forces a change", async ({ page, browser }) => {
    const member = await createThrowaway({});
    const memberContext = await anonymousContext(browser);
    try {
      const memberPage = await memberContext.newPage();
      await login(memberPage, member.studentNumber, member.password);
      await expect(memberPage).toHaveURL("/");

      await page.setExtraHTTPHeaders({ "x-forwarded-for": randomClientIp() });
      await page.goto("/members/manage");
      await page.getByPlaceholder("学籍番号で検索").fill(member.studentNumber);
      const row = page.getByRole("row").filter({ hasText: member.studentNumber });
      await expect(row).toContainText(member.name);
      await expect(row).not.toContainText("パスワード未変更");
      await row.getByRole("button", { name: "PWリセット", exact: true }).click();
      await page.getByRole("dialog", { name: "パスワードリセットの確認" })
        .getByRole("button", { name: "リセットする", exact: true }).click();

      const reveal = page.getByRole("dialog", { name: "パスワードをリセットしました" });
      await expect(reveal).toBeVisible();
      await expect(reveal.getByRole("button", { name: "コピー", exact: true })).toBeVisible();
      const newPassword = (await reveal.getByTestId("revealed-password").textContent())?.trim() ?? "";
      expect(newPassword).toHaveLength(16);
      // Clicking outside must not dismiss it; only the close button does.
      await page.mouse.click(5, 5);
      await expect(reveal).toBeVisible();
      await reveal.getByRole("button", { name: "閉じる", exact: true }).first().click();
      await expect(reveal).toBeHidden();
      await expect(row).toContainText("パスワード未変更");

      // The member's existing session was revoked by the password change.
      await memberPage.goto("/applications");
      await expect(memberPage).toHaveURL("/login");
      await login(memberPage, member.studentNumber, newPassword);
      await expect(memberPage).toHaveURL("/settings");
      await expect(memberPage.getByText("パスワードの変更が必要です", { exact: true })).toBeVisible();
    } finally {
      await memberContext.close();
      await retireThrowaway(member.userId);
    }
  });
});
