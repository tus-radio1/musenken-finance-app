import type { NextConfig } from "next";
import { withSentryConfig } from "@sentry/nextjs/config";

// Source maps are uploaded only when a build has an auth token, so CI and E2E
// builds (which have none) make no network call to Sentry.
const sentryAuthToken = process.env.SENTRY_AUTH_TOKEN;
const canUploadToSentry = Boolean(sentryAuthToken);

// Sentry organization and project that receive the source maps. Slugs are not
// secret; only the auth token is.
const SENTRY_ORG = "i-5r";
const SENTRY_PROJECT = "musenken-finance-app";

const nextConfig: NextConfig = {
  async headers() {
    return [
      {
        // Apply security headers to all routes. Content-Security-Policy is set
        // per request by proxy.ts, because it carries a fresh script nonce.
        source: "/(.*)",
        headers: [
          {
            key: "X-Frame-Options",
            value: "DENY",
          },
          {
            key: "X-Content-Type-Options",
            value: "nosniff",
          },
          {
            key: "Referrer-Policy",
            value: "strict-origin-when-cross-origin",
          },
          {
            key: "Permissions-Policy",
            value:
              "camera=(), microphone=(), geolocation=(), interest-cohort=()",
          },
          {
            key: "Strict-Transport-Security",
            value: "max-age=63072000; includeSubDomains; preload",
          },
        ],
      },
      {
        // A signed receipt redirects to a private object URL. Do not send the
        // application's URL or path as a referrer to the storage host.
        source: "/api/receipts",
        headers: [
          {
            key: "Referrer-Policy",
            value: "no-referrer",
          },
        ],
      },
    ];
  },
};

export default withSentryConfig(nextConfig, {
  authToken: sentryAuthToken,
  org: SENTRY_ORG,
  project: SENTRY_PROJECT,
  telemetry: false,
  silent: true,
  // `silent` hides the upload log, so surface a failed release or upload (an
  // expired or wrong token) as a build warning. The build itself continues.
  errorHandler: (err) => {
    console.warn(`[sentry] source map upload failed: ${err.message}`);
  },
  // `delete: true` removes every client source map from the build output after
  // the upload, so none is ever served. It is explicit rather than relying on
  // the SDK default.
  sourcemaps: {
    upload: canUploadToSentry,
    injectDebugIds: canUploadToSentry,
    delete: true,
  },
  release: { create: canUploadToSentry, finalize: canUploadToSentry },
  // Errors only: leave tracing and Replay code out of the bundles.
  bundleSizeOptimizations: {
    excludeTracing: true,
    excludeReplayIframe: true,
    excludeReplayShadowDom: true,
    excludeReplayWorker: true,
  },
});
