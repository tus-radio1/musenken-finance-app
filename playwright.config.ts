import { defineConfig, devices } from "@playwright/test";

// Override when port 3000 is taken by another local dev server.
const PORT = process.env.E2E_PORT ?? "3000";

const RESPONSIVE_SPEC = /responsive\.spec\.ts$/;
// Phone-only functional spec: the mobile project runs it, desktop skips it.
const MOBILE_SPEC = /mobile-expenses\.spec\.ts$/;

export default defineConfig({
  testDir: "./e2e",
  globalSetup: "./e2e/global-setup.ts",
  fullyParallel: false,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 1 : 0,
  workers: 1,
  reporter: [["list"], ["html", { open: "never" }]],
  use: {
    baseURL: `http://127.0.0.1:${PORT}`,
    trace: "on-first-retry",
    screenshot: "only-on-failure",
  },
  // Functional specs run on desktop only to keep CI time flat; the responsive
  // spec runs on every device class, and the mobile-only spec runs on the phone
  // project alone. Only Chromium is installed in CI, so the iPad descriptor is
  // forced onto Chromium.
  // Keep "desktop" first: global-setup reads config.projects[0].use.baseURL.
  projects: [
    {
      name: "desktop",
      testIgnore: MOBILE_SPEC,
      use: { ...devices["Desktop Chrome"], viewport: { width: 1440, height: 1000 } },
    },
    {
      // 810px wide: at or above the md (768px) breakpoint, so the sidebar layout.
      name: "tablet",
      testMatch: RESPONSIVE_SPEC,
      use: { ...devices["iPad (gen 7)"], defaultBrowserType: "chromium" },
    },
    {
      // 412px wide: below md, so the hamburger menu and bottom navigation.
      name: "mobile",
      testMatch: [RESPONSIVE_SPEC, MOBILE_SPEC],
      use: { ...devices["Pixel 7"] },
    },
  ],
  webServer: {
    command: `npm run start -- -p ${PORT}`,
    // Wait for Next.js readiness without probing an unopened local port.
    wait: { stdout: /Ready in/ },
    reuseExistingServer: false,
    timeout: 60_000,
  },
});
