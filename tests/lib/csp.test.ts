import { describe, expect, it } from "vitest";
import {
  buildContentSecurityPolicy,
  createNonce,
  type CspEnvironment,
} from "@/lib/csp";

const NONCE = "bm9uY2UtZm9yLXRlc3Q=";
const SENTRY_DSN = "https://publickey@o123.ingest.us.sentry.io/456";

const production: CspEnvironment = {
  isProduction: true,
  isVercelDeployment: true,
  supabaseUrl: "https://project-ref.supabase.co",
};

function directiveOf(csp: string, name: string): string {
  return csp.split("; ").find((directive) => directive.startsWith(`${name} `)) ?? "";
}

describe("script-src", () => {
  it("allows scripts only by the request nonce in production", () => {
    const scriptSrc = directiveOf(buildContentSecurityPolicy(NONCE, production), "script-src");

    expect(scriptSrc).toBe(
      `script-src 'self' 'nonce-${NONCE}' 'strict-dynamic' https://vercel.live`,
    );
    expect(scriptSrc).not.toContain("'unsafe-eval'");
    expect(scriptSrc).not.toContain("'unsafe-inline'");
  });

  it("omits the Vercel toolbar origin outside Vercel", () => {
    const csp = buildContentSecurityPolicy(NONCE, { ...production, isVercelDeployment: false });

    expect(directiveOf(csp, "script-src")).toBe(`script-src 'self' 'nonce-${NONCE}' 'strict-dynamic'`);
  });

  it("adds 'unsafe-eval' in development only, still without 'unsafe-inline'", () => {
    const csp = buildContentSecurityPolicy(NONCE, {
      isProduction: false,
      isVercelDeployment: false,
      supabaseUrl: "http://127.0.0.1:54321",
    });

    expect(directiveOf(csp, "script-src")).toBe(
      `script-src 'self' 'nonce-${NONCE}' 'strict-dynamic' 'unsafe-eval'`,
    );
  });
});

describe("other directives", () => {
  it("keeps inline styles allowed without a style nonce, which would disable 'unsafe-inline'", () => {
    const csp = buildContentSecurityPolicy(NONCE, production);

    expect(directiveOf(csp, "style-src")).toBe("style-src 'self' 'unsafe-inline'");
  });

  it("keeps the fixed framing, base, form and object restrictions", () => {
    const csp = buildContentSecurityPolicy(NONCE, production);

    expect(csp).toContain("default-src 'self'");
    expect(csp).toContain("frame-ancestors 'none'");
    expect(csp).toContain("base-uri 'self'");
    expect(csp).toContain("form-action 'self'");
    expect(csp).toContain("object-src 'none'");
  });
});

describe("receipt upload connect-src", () => {
  it("keeps the configured Supabase origin and omits the local origin in production", () => {
    const csp = buildContentSecurityPolicy(NONCE, production);

    expect(csp).toContain("connect-src 'self' https://*.supabase.co wss://*.supabase.co https://project-ref.supabase.co");
    expect(csp).not.toContain("http://127.0.0.1:54321");
  });

  it("allows the fixed local Supabase origin during local development", () => {
    const csp = buildContentSecurityPolicy(NONCE, {
      isProduction: false,
      isVercelDeployment: false,
      supabaseUrl: "http://127.0.0.1:54321",
    });

    expect(csp).toContain("http://127.0.0.1:54321");
  });

  it("allows the Realtime WebSocket of a local http Supabase stack", () => {
    const csp = buildContentSecurityPolicy(NONCE, { ...production, supabaseUrl: "http://127.0.0.1:54321" });

    expect(directiveOf(csp, "connect-src")).toBe(
      "connect-src 'self' https://*.supabase.co wss://*.supabase.co http://127.0.0.1:54321 ws://127.0.0.1:54321",
    );
  });

  it("ignores a Supabase URL that does not parse", () => {
    const csp = buildContentSecurityPolicy(NONCE, { ...production, supabaseUrl: "not a url" });

    expect(directiveOf(csp, "connect-src")).toBe(
      "connect-src 'self' https://*.supabase.co wss://*.supabase.co",
    );
  });
});

describe("Sentry connect-src", () => {
  it("leaves connect-src unchanged without a DSN", () => {
    const csp = buildContentSecurityPolicy(NONCE, production);

    expect(csp).toContain(
      "connect-src 'self' https://*.supabase.co wss://*.supabase.co https://project-ref.supabase.co;",
    );
    expect(csp).not.toContain("sentry");
  });

  it("adds only the ingest origin from the DSN, without the public key or project path", () => {
    const csp = buildContentSecurityPolicy(NONCE, { ...production, sentryDsn: SENTRY_DSN });

    expect(csp).toContain(
      "connect-src 'self' https://*.supabase.co wss://*.supabase.co https://project-ref.supabase.co https://o123.ingest.us.sentry.io;",
    );
    expect(csp).not.toContain("publickey");
    expect(csp).not.toContain("/456");
  });

  it.each(["not a dsn", "http://publickey@o123.ingest.us.sentry.io/456", ""])(
    "ignores a DSN that is not an https URL (%j)",
    (dsn) => {
      const csp = buildContentSecurityPolicy(NONCE, { ...production, sentryDsn: dsn });

      expect(csp).not.toContain("sentry");
    },
  );
});

describe("createNonce", () => {
  it("returns 128 random bits as base64, different on every call", () => {
    const nonces = new Set(Array.from({ length: 50 }, () => createNonce()));

    expect(nonces.size).toBe(50);
    for (const nonce of nonces) {
      expect(nonce).toMatch(/^[A-Za-z0-9+/]{22}==$/);
    }
  });
});
