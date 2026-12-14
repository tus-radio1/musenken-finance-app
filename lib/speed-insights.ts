// Vercel Speed Insights helpers (Issue #79).
//
// Speed Insights is rendered on the Vercel Production deployment only. Outside
// Vercel the package loads its script from /_vercel/speed-insights (404 under
// `next start`) or, in development, from va.vercel-scripts.com (blocked by the
// CSP), and preview data would only spend the project's data-point quota.

import type { BeforeSendMiddleware } from "@vercel/speed-insights";

export function isSpeedInsightsEnabled(
  vercelEnv: string | undefined = process.env.VERCEL_ENV,
): boolean {
  return vercelEnv === "production";
}

// Query strings carry list filters such as member search text, and fragments
// are client state. Report the path only.
export const dropQueryAndHash: BeforeSendMiddleware = (event) => {
  const url = new URL(event.url);
  url.search = "";
  url.hash = "";
  return { ...event, url: url.toString() };
};
