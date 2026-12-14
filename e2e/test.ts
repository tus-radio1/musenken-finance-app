// Playwright's `test` with a guard that fails any test whose pages report a
// Content Security Policy violation. Specs import `test` and `expect` from here
// instead of "@playwright/test", so every E2E run also checks the CSP.
import { test as base, expect, type BrowserContext, type Page } from "@playwright/test";

export * from "@playwright/test";

// Chromium logs every blocked script, style, connection or eval as a console
// error that names the Content Security Policy.
const CSP_VIOLATION = /Content Security Policy/i;

function collectViolations(context: BrowserContext, violations: string[]): void {
  const watch = (page: Page) => {
    page.on("console", (message) => {
      if (message.type() === "error" && CSP_VIOLATION.test(message.text())) {
        violations.push(`${page.url()}: ${message.text()}`);
      }
    });
  };
  context.pages().forEach(watch);
  context.on("page", watch);
}

export const test = base.extend<{ cspGuard: void }>({
  cspGuard: [
    async ({ context, browser }, runTest) => {
      const violations: string[] = [];
      collectViolations(context, violations);

      // Some specs open extra contexts (another user, a signed-out session);
      // watch those too for the length of the test.
      const newContext = browser.newContext;
      browser.newContext = async (...args) => {
        const created = await newContext.apply(browser, args);
        collectViolations(created, violations);
        return created;
      };
      try {
        await runTest();
      } finally {
        browser.newContext = newContext;
      }

      expect(violations, "Content Security Policy violations").toEqual([]);
    },
    { auto: true },
  ],
});
