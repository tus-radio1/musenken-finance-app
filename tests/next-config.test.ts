import { afterEach, describe, expect, it, vi } from "vitest";

// Capture the options passed to withSentryConfig without running the SDK.
const { withSentryConfigMock } = vi.hoisted(() => ({
  withSentryConfigMock: vi.fn((...args: [config: unknown, options: unknown]) => args[0]),
}));

vi.mock("@sentry/nextjs/config", () => ({
  withSentryConfig: withSentryConfigMock,
}));

afterEach(() => {
  vi.unstubAllEnvs();
  withSentryConfigMock.mockClear();
});

describe("static security headers", () => {
  it("leaves Content-Security-Policy to proxy.ts, so two policies never stack", async () => {
    vi.resetModules();
    const config = (await import("../next.config")).default;
    const headers = (await config.headers?.()) ?? [];

    const keys = headers.flatMap((route) => route.headers.map((header) => header.key.toLowerCase()));
    expect(keys).toContain("x-frame-options");
    expect(keys).not.toContain("content-security-policy");
  });
});

describe("Sentry source map upload", () => {
  type SentryBuildOptions = {
    authToken?: string;
    org?: string;
    project?: string;
    sourcemaps: { upload: boolean; injectDebugIds: boolean; delete: boolean };
    release: { create: boolean; finalize: boolean };
  };

  async function loadSentryOptions(token: string | undefined): Promise<SentryBuildOptions> {
    vi.stubEnv("SENTRY_AUTH_TOKEN", token);
    vi.resetModules();
    await import("../next.config");
    return withSentryConfigMock.mock.calls[0][1] as SentryBuildOptions;
  }

  it("uploads source maps and creates a release when an auth token is set", async () => {
    const options = await loadSentryOptions("sntrys_dummy");

    expect(options.sourcemaps.upload).toBe(true);
    expect(options.sourcemaps.injectDebugIds).toBe(true);
    expect(options.release).toEqual({ create: true, finalize: true });
    expect(options.authToken).toBe("sntrys_dummy");
  });

  it.each([undefined, ""])("makes no upload or release without an auth token (%j)", async (token) => {
    const options = await loadSentryOptions(token);

    expect(options.sourcemaps.upload).toBe(false);
    expect(options.sourcemaps.injectDebugIds).toBe(false);
    expect(options.release).toEqual({ create: false, finalize: false });
  });

  it("always targets the Sentry organization and project", async () => {
    const withToken = await loadSentryOptions("sntrys_dummy");
    const withoutToken = await loadSentryOptions(undefined);

    for (const options of [withToken, withoutToken]) {
      expect(options.org).toBe("i-5r");
      expect(options.project).toBe("musenken-finance-app");
    }
  });

  it("removes client source maps from the build output after the upload", async () => {
    const options = await loadSentryOptions("sntrys_dummy");

    expect(options.sourcemaps.delete).toBe(true);
  });
});
