import type { NextConfig } from "next";
import { withSentryConfig } from "@sentry/nextjs/config";

const isVercelDeployment = process.env.VERCEL === "1";
const supabaseOrigin = (() => {
  try {
    return process.env.NEXT_PUBLIC_SUPABASE_URL
      ? new URL(process.env.NEXT_PUBLIC_SUPABASE_URL).origin
      : "";
  } catch {
    return "";
  }
})();

// Sentry ingest origin derived from the DSN (no tunnel route). Empty without a
// DSN, and for anything that is not an https URL. `URL.origin` drops the
// public key (userinfo) and the project path.
const sentryOrigin = (() => {
  try {
    const dsn = process.env.NEXT_PUBLIC_SENTRY_DSN;
    if (!dsn) return "";
    const url = new URL(dsn);
    return url.protocol === "https:" ? url.origin : "";
  } catch {
    return "";
  }
})();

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
        // Apply security headers to all routes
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
          {
            key: "Content-Security-Policy",
            value: [
              "default-src 'self'",
              [
                "script-src",
                "'self'",
                "'unsafe-inline'",
                "'unsafe-eval'",
                isVercelDeployment ? "https://vercel.live" : "",
              ]
                .filter(Boolean)
                .join(" "),
              "style-src 'self' 'unsafe-inline'",
              "img-src 'self' data: blob: https://*.supabase.co",
              "font-src 'self'",
              [
                "connect-src",
                "'self'",
                "https://*.supabase.co",
                "wss://*.supabase.co",
                ...(!isVercelDeployment && process.env.NODE_ENV !== "production"
                  ? ["http://127.0.0.1:54321"]
                  : []),
                supabaseOrigin,
                sentryOrigin,
              ].filter(Boolean).join(" "),
              "frame-ancestors 'none'",
              "base-uri 'self'",
              "form-action 'self'",
              "object-src 'none'",
            ].join("; "),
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
