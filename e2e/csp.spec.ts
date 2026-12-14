import { test, expect } from "./test";
import { authPath } from "./support";

// Every page is served with a nonce-based script policy, and the main screens
// render without a CSP violation (the guard in ./test fails the test on one).

function scriptSourceOf(csp: string): string {
  return csp.split("; ").find((directive) => directive.startsWith("script-src ")) ?? "";
}

const MAIN_SCREENS = [
  "/",
  "/applications",
  "/ledger",
  "/budget",
  "/cash-box",
  "/subsidies",
  "/subsidies/manage",
  "/members",
  "/members/manage",
  "/audit-logs",
  "/admin/monitoring",
  "/settings",
];

test.describe("signed out", () => {
  test.use({ storageState: { cookies: [], origins: [] } });

  test("the login page allows scripts only by a per-request nonce", async ({ page }) => {
    const first = await page.goto("/login");
    const csp = (await first?.headerValue("content-security-policy")) ?? "";
    const scriptSrc = scriptSourceOf(csp);

    expect(scriptSrc).toMatch(/'nonce-[A-Za-z0-9+/=]+'/);
    expect(scriptSrc).toContain("'strict-dynamic'");
    expect(scriptSrc).not.toContain("'unsafe-eval'");
    expect(scriptSrc).not.toContain("'unsafe-inline'");
    await expect(page.getByRole("button", { name: "ログイン" })).toBeVisible();

    const second = await page.goto("/login");
    expect(await second?.headerValue("content-security-policy")).not.toBe(csp);
  });
});

test.describe("signed in as admin", () => {
  test.use({ storageState: authPath("admin") });

  for (const path of MAIN_SCREENS) {
    test(`${path} renders and hydrates without a CSP violation`, async ({ page }) => {
      const response = await page.goto(path);

      expect(response?.status()).toBe(200);
      expect(new URL(page.url()).pathname).toBe(path);
      expect(scriptSourceOf((await response?.headerValue("content-security-policy")) ?? "")).toContain(
        "'nonce-",
      );
      await page.waitForLoadState("networkidle");
      await expect(page.locator("main")).toBeVisible();
    });
  }
});
