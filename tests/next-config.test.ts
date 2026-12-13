import { afterEach, describe, expect, it, vi } from "vitest";

afterEach(() => {
  vi.unstubAllEnvs();
});

async function loadConnectSource(): Promise<string> {
  vi.resetModules();
  const config = (await import("../next.config")).default;
  const headers = await config.headers?.();
  const contentSecurityPolicy = headers?.[0]?.headers.find((header) => header.key === "Content-Security-Policy");
  return contentSecurityPolicy?.value ?? "";
}

describe("receipt upload CSP", () => {
  it("keeps the configured Supabase origin and omits the local origin in production", async () => {
    vi.stubEnv("VERCEL", "1");
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("NEXT_PUBLIC_SUPABASE_URL", "https://project-ref.supabase.co");

    const csp = await loadConnectSource();

    expect(csp).toContain("connect-src 'self' https://*.supabase.co wss://*.supabase.co https://project-ref.supabase.co");
    expect(csp).not.toContain("http://127.0.0.1:54321");
  });

  it("allows the fixed local Supabase origin during local development", async () => {
    vi.stubEnv("VERCEL", "");
    vi.stubEnv("NODE_ENV", "development");
    vi.stubEnv("NEXT_PUBLIC_SUPABASE_URL", "http://127.0.0.1:54321");

    const csp = await loadConnectSource();

    expect(csp).toContain("http://127.0.0.1:54321");
  });
});

describe("Sentry CSP", () => {
  const SENTRY_DSN = "https://publickey@o123.ingest.us.sentry.io/456";

  async function loadProductionCsp(dsn: string | undefined): Promise<string> {
    vi.stubEnv("VERCEL", "1");
    vi.stubEnv("NODE_ENV", "production");
    vi.stubEnv("NEXT_PUBLIC_SUPABASE_URL", "https://project-ref.supabase.co");
    vi.stubEnv("NEXT_PUBLIC_SENTRY_DSN", dsn);
    return loadConnectSource();
  }

  it("leaves connect-src unchanged without a DSN", async () => {
    const csp = await loadProductionCsp(undefined);

    expect(csp).toContain(
      "connect-src 'self' https://*.supabase.co wss://*.supabase.co https://project-ref.supabase.co;",
    );
    expect(csp).not.toContain("sentry");
  });

  it("adds only the ingest origin from the DSN, without the public key or project path", async () => {
    const csp = await loadProductionCsp(SENTRY_DSN);

    expect(csp).toContain(
      "connect-src 'self' https://*.supabase.co wss://*.supabase.co https://project-ref.supabase.co https://o123.ingest.us.sentry.io;",
    );
    expect(csp).not.toContain("publickey");
    expect(csp).not.toContain("/456");
  });

  it.each(["not a dsn", "http://publickey@o123.ingest.us.sentry.io/456", ""])(
    "ignores a DSN that is not an https URL (%j)",
    async (dsn) => {
      const csp = await loadProductionCsp(dsn);

      expect(csp).not.toContain("sentry");
    },
  );
});
