import { randomBytes, randomInt } from "node:crypto";
import { test, expect, type Browser, type BrowserContext } from "@playwright/test";
import { authPath, localAdmin, uniqueDescription } from "./support";

// Issue #74: 会計 adds a member from /members/manage. This is the only check of
// the whole seam: Server Action -> Auth admin API -> operator-JWT RPC
// (initialize_member) -> one-time password reveal -> forced password change.
// Unit tests mock Supabase, so they cannot catch an RLS/RPC authority regression
// (BUG-01, #62: 会計 could create the Auth user but not the profile).

// Reserved range for this spec (password-change 9600000-9699999, member-soft-delete
// 9700000-9799999, fixture users 9900001+).
const STUDENT_NUMBER_MIN = 9800000;
const STUDENT_NUMBER_MAX_EXCLUSIVE = 9900000;
const PICK_ATTEMPTS = 20;
const TEMP_ROLE_NAME = "仮部員";
const STUDENT_NUMBER_TAKEN_MESSAGE = "この学籍番号はすでに登録されています";

test.use({ storageState: authPath("accounting") });

// Student numbers handed to the UI by this spec; cleaned up after every test.
const usedStudentNumbers: string[] = [];

function emailOf(studentNumber: string): string {
  return `${studentNumber}@ed.tus.ac.jp`;
}

// A fresh documentation-range IP per context keeps the per-IP login limiter isolated.
function randomClientIp(): string {
  return `2001:db8:${randomBytes(10).toString("hex").match(/.{4}/g)!.join(":")}:1`;
}

async function listAuthEmails(): Promise<Set<string>> {
  const admin = localAdmin();
  const emails = new Set<string>();
  for (let page = 1; ; page++) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 100 });
    if (error) throw error;
    for (const user of data.users) if (user.email) emails.add(user.email);
    if (data.users.length < 100) return emails;
  }
}

// Banned and soft-deleted members keep their Auth user and profile, so a number is
// free only when neither a profile nor an Auth user already uses it.
async function pickFreeStudentNumber(): Promise<string> {
  const emails = await listAuthEmails();
  for (let attempt = 0; attempt < PICK_ATTEMPTS; attempt++) {
    const candidate = String(randomInt(STUDENT_NUMBER_MIN, STUDENT_NUMBER_MAX_EXCLUSIVE));
    if (emails.has(emailOf(candidate))) continue;
    const { data, error } = await localAdmin().from("profiles").select("id").eq("student_number", candidate);
    if (error) throw error;
    if (data.length === 0) {
      usedStudentNumbers.push(candidate);
      return candidate;
    }
  }
  throw new Error("No free student number in the reserved E2E range");
}

// Never delete the Auth user: ban it and soft-delete the profile, like the other
// member specs. Throws on any error so a leftover active member fails the run.
test.afterEach(async () => {
  const admin = localAdmin();
  const studentNumbers = usedStudentNumbers.splice(0);
  if (studentNumbers.length === 0) return;
  const emails = new Set(studentNumbers.map(emailOf));
  const authUsers = [];
  for (let page = 1; ; page++) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: 100 });
    if (error) throw error;
    authUsers.push(...data.users.filter((user) => user.email && emails.has(user.email)));
    if (data.users.length < 100) break;
  }
  for (const user of authUsers) {
    const banned = await admin.auth.admin.updateUserById(user.id, { ban_duration: "876000h" });
    if (banned.error) throw banned.error;
    const roles = await admin.from("user_roles").delete().eq("user_id", user.id);
    if (roles.error) throw roles.error;
    const marked = await admin.from("profiles").update({ deleted_at: new Date().toISOString() })
      .eq("id", user.id).is("deleted_at", null);
    if (marked.error) throw marked.error;
  }
});

async function anonymousContext(browser: Browser): Promise<BrowserContext> {
  return browser.newContext({
    storageState: { cookies: [], origins: [] },
    extraHTTPHeaders: { "x-forwarded-for": randomClientIp() },
  });
}

test("accounting adds a member, reveals the one-time password and the member is forced to change it", async ({ page, browser }) => {
  const studentNumber = await pickFreeStudentNumber();
  const name = uniqueDescription("Added member");
  const admin = localAdmin();

  await page.goto("/members/manage");
  await page.getByRole("button", { name: "部員を追加", exact: true }).click();
  const form = page.getByRole("dialog", { name: "部員を追加" });
  await form.getByLabel("氏名", { exact: true }).fill(name);
  await form.getByLabel("学籍番号（7桁）", { exact: true }).fill(studentNumber);
  await form.getByRole("combobox", { name: "学年", exact: true }).click();
  await page.getByRole("option", { name: "3年", exact: true }).click();
  await form.getByRole("button", { name: "追加する", exact: true }).click();

  const reveal = page.getByRole("dialog", { name: "部員を追加しました" });
  await expect(reveal).toBeVisible();
  await expect(reveal).toContainText(`${name} さん（${studentNumber}）`);
  await expect(reveal).toContainText("有効期限は");
  const password = (await reveal.getByTestId("revealed-password").textContent())?.trim() ?? "";
  expect(password.length).toBeGreaterThan(0);
  await reveal.getByRole("button", { name: "閉じる", exact: true }).first().click();
  await expect(reveal).toBeHidden();

  // The new row shows up in the list (found by student number, not by position).
  await page.getByPlaceholder("学籍番号で検索").fill(studentNumber);
  const row = page.getByRole("row").filter({ hasText: studentNumber });
  await expect(row).toContainText(name);
  await expect(row).toContainText(TEMP_ROLE_NAME);
  await expect(row).toContainText("パスワード未変更");

  // The database holds the profile, the provisional role and the forced-change flags.
  await expect.poll(async () => {
    const { data, error } = await admin.from("profiles")
      .select("id, name, grade, deleted_at, user_roles(roles(name))")
      .eq("student_number", studentNumber).maybeSingle();
    if (error) throw error;
    return data && {
      name: data.name,
      grade: data.grade,
      deleted: data.deleted_at !== null,
      roles: data.user_roles.map((assignment) => assignment.roles?.name),
    };
  }).toEqual({ name, grade: 3, deleted: false, roles: [TEMP_ROLE_NAME] });
  const { data: profile, error: profileError } = await admin.from("profiles")
    .select("id").eq("student_number", studentNumber).single();
  if (profileError) throw profileError;
  const { data: authUser, error: authError } = await admin.auth.admin.getUserById(profile.id);
  if (authError) throw authError;
  expect(authUser.user.app_metadata.must_change_password).toBe(true);
  const expiresAt = Date.parse(String(authUser.user.app_metadata.temp_password_expires_at));
  expect(expiresAt).toBeGreaterThan(Date.now());

  // The revealed password logs the new member in, and only /settings is reachable.
  const context = await anonymousContext(browser);
  try {
    const memberPage = await context.newPage();
    await memberPage.goto("/login");
    await memberPage.getByLabel("学籍番号（7桁）").fill(studentNumber);
    await memberPage.getByLabel("パスワード", { exact: true }).fill(password);
    await memberPage.getByRole("button", { name: "ログイン", exact: true }).click();
    await expect(memberPage).toHaveURL("/settings");
    await expect(memberPage.getByText("パスワードの変更が必要です", { exact: true })).toBeVisible();
    await memberPage.goto("/applications");
    await expect(memberPage).toHaveURL("/settings");
  } finally {
    await context.close();
  }
});

test("adding an already registered student number is refused without a second account", async ({ page }) => {
  const studentNumber = await pickFreeStudentNumber();
  const admin = localAdmin();
  const created = await admin.auth.admin.createUser({
    email: emailOf(studentNumber),
    password: `Aa1${randomBytes(18).toString("base64url")}`,
    email_confirm: true,
    app_metadata: { e2e_throwaway: true },
  });
  if (created.error) throw created.error;

  await page.goto("/members/manage");
  await page.getByRole("button", { name: "部員を追加", exact: true }).click();
  const form = page.getByRole("dialog", { name: "部員を追加" });
  await form.getByLabel("氏名", { exact: true }).fill(uniqueDescription("Duplicate member"));
  await form.getByLabel("学籍番号（7桁）", { exact: true }).fill(studentNumber);
  await form.getByRole("button", { name: "追加する", exact: true }).click();

  // The form stays open with the error toast and no reveal dialog appears.
  await expect(page.getByText(STUDENT_NUMBER_TAKEN_MESSAGE, { exact: true })).toBeVisible();
  await expect(form).toBeVisible();
  await expect(page.getByRole("dialog", { name: "部員を追加しました" })).toHaveCount(0);
  const { data, error } = await admin.from("profiles").select("id").eq("student_number", studentNumber);
  if (error) throw error;
  expect(data).toEqual([]);
});
