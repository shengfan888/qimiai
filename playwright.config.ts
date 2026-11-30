import { defineConfig } from "@playwright/test";
export default defineConfig({
  testDir: "tests/browser",
  workers: 1,
  fullyParallel: false,
  timeout: 90000,
  expect: { timeout: 15000 },
  retries: 0,
  forbidOnly: !!process.env.CI,
  reporter: "list",
  outputDir: ".local/browser-results",
  use: {
    actionTimeout: 15000,
    navigationTimeout: 20000,
    channel: process.env.FDE_E2E_BROWSER_CHANNEL || "chrome",
    headless: true,
    viewport: { width: 1440, height: 1000 },
    screenshot: "only-on-failure",
    trace: "retain-on-failure",
  },
});
