import type { ErrorEvent } from "@sentry/nextjs";
import { afterEach, describe, expect, it, vi } from "vitest";
import {
  createSentryOptions,
  maskSensitiveText,
  scrubBreadcrumb,
  scrubEvent,
  withoutSessionIntegrations,
} from "@/lib/sentry-options";

afterEach(() => {
  vi.unstubAllEnvs();
});

const DSN = "https://publickey@o123.ingest.us.sentry.io/456";

function buildEvent(overrides: Partial<ErrorEvent> = {}): ErrorEvent {
  return {
    type: undefined,
    event_id: "0123456789abcdef0123456789abcdef",
    timestamp: 1_700_000_000,
    platform: "javascript",
    level: "error",
    release: "abc123",
    environment: "production",
    server_name: "ip-10-0-0-1",
    modules: { next: "16.5.0" },
    fingerprint: ["custom"],
    transaction: "GET /members/1234567",
    message: "failed for member 1234567 (a.b@example.com)",
    user: { id: "user-1", email: "a.b@example.com", ip_address: "203.0.113.5" },
    extra: { studentNumber: "1234567", note: "secret" },
    tags: { route: "/members/1234567", runtime: "node" },
    request: {
      url: "https://app.example.com/members/1234567?email=a.b@example.com#top",
      method: "POST",
      data: { password: "hunter2" },
      cookies: { "sb-auth-token": "token" },
      headers: { cookie: "sb-auth-token=token", authorization: "Bearer x" },
      query_string: "email=a.b@example.com",
    },
    contexts: {
      runtime: { name: "node", version: "v24.0.0" },
      os: { name: "Linux" },
      browser: { name: "Chrome", version: "130" },
      trace: { trace_id: "t", span_id: "s" },
      device: { family: "Desktop" },
      culture: { locale: "ja-JP" },
    },
    breadcrumbs: [
      {
        type: "http",
        category: "fetch",
        level: "info",
        message: "POST /api for 7654321",
        timestamp: 1_700_000_001,
        data: { url: "/api?email=a.b@example.com", body: "secret" },
      },
    ],
    exception: {
      values: [
        {
          type: "Error",
          value: "Cannot update 1234567: a.b@example.com not found",
          mechanism: { type: "generic", handled: false },
          stacktrace: {
            frames: [
              {
                filename: "app:///_next/static/chunks/app/page.js",
                function: "updateMember",
                lineno: 10,
                colno: 5,
                in_app: true,
                vars: { studentNumber: "1234567" },
                pre_context: ["const a = 1234567;"],
                context_line: "throw new Error(email)",
                post_context: ["a.b@example.com"],
              },
            ],
          },
        },
      ],
    },
    debug_meta: { images: [{ type: "sourcemap", code_file: "page.js", debug_id: "d" }] },
    ...overrides,
  };
}

describe("createSentryOptions", () => {
  it("disables the SDK when there is no DSN", () => {
    const options = createSentryOptions(undefined, "development");

    expect(options.enabled).toBe(false);
    expect(options.dsn).toBeUndefined();
  });

  it("enables the SDK when a DSN is set and fixes the privacy settings", () => {
    const options = createSentryOptions(DSN, "production");

    expect(options.enabled).toBe(true);
    expect(options.dsn).toBe(DSN);
    expect(options.environment).toBe("production");
    expect(options.sendDefaultPii).toBe(false);
    expect(options).not.toHaveProperty("tracesSampleRate");
    expect(options.tracePropagationTargets).toEqual([]);
  });

  it("ignores ResizeObserver noise and aborted fetches", () => {
    const { ignoreErrors } = createSentryOptions(DSN, "production");

    expect(ignoreErrors).toEqual(
      expect.arrayContaining([
        "ResizeObserver loop limit exceeded",
        "ResizeObserver loop completed with undelivered notifications",
        "AbortError",
      ]),
    );
  });

  it("wires the scrubbers into beforeSend and beforeBreadcrumb", () => {
    const options = createSentryOptions(DSN, "production");

    expect(options.beforeSend).toBe(scrubEvent);
    expect(options.beforeBreadcrumb).toBe(scrubBreadcrumb);
  });

  it("removes only the browser session integration from the defaults", () => {
    const { integrations } = createSentryOptions(DSN, "production");
    const defaults = [{ name: "BrowserSession" }, { name: "Dedupe" }, { name: "GlobalHandlers" }];

    expect(integrations(defaults)).toEqual([{ name: "Dedupe" }, { name: "GlobalHandlers" }]);
    expect(withoutSessionIntegrations([{ name: "Dedupe" }])).toEqual([{ name: "Dedupe" }]);
  });
});

describe("sentryOptions (environment)", () => {
  it("reads the DSN and the Vercel environment from NEXT_PUBLIC_* variables", async () => {
    vi.stubEnv("NEXT_PUBLIC_SENTRY_DSN", DSN);
    vi.stubEnv("NEXT_PUBLIC_VERCEL_ENV", "preview");
    vi.resetModules();

    const { sentryOptions } = await import("@/lib/sentry-options");

    expect(sentryOptions.enabled).toBe(true);
    expect(sentryOptions.environment).toBe("preview");
  });

  it("falls back to the development environment and stays disabled without a DSN", async () => {
    vi.stubEnv("NEXT_PUBLIC_SENTRY_DSN", "");
    vi.stubEnv("NEXT_PUBLIC_VERCEL_ENV", undefined);
    vi.resetModules();

    const { sentryOptions } = await import("@/lib/sentry-options");

    expect(sentryOptions.enabled).toBe(false);
    expect(sentryOptions.environment).toBe("development");
  });
});

describe("maskSensitiveText", () => {
  it.each([
    ["mail a.b@example.com now", "mail [email] now"],
    ["student 1234567 failed", "student [student-number] failed"],
    ["1234567@ed.example.ac.jp", "[email]"],
    ["id=1234567,other=7654321", "id=[student-number],other=[student-number]"],
  ])("masks %s", (input, expected) => {
    expect(maskSensitiveText(input)).toBe(expected);
  });

  it.each(["123456", "12345678", "abc1234567x", "plain text"])(
    "keeps %s untouched",
    (input) => {
      expect(maskSensitiveText(input)).toBe(input);
    },
  );
});

describe("scrubEvent", () => {
  it("drops request bodies, cookies, headers and query strings", () => {
    const result = scrubEvent(buildEvent());

    expect(result.request).toEqual({
      url: "https://app.example.com/members/[student-number]",
      method: "POST",
    });
  });

  it("drops user, extra, server_name, modules and fingerprint", () => {
    const result = scrubEvent(buildEvent());

    expect(result).not.toHaveProperty("user");
    expect(result).not.toHaveProperty("extra");
    expect(result).not.toHaveProperty("server_name");
    expect(result).not.toHaveProperty("modules");
    expect(result).not.toHaveProperty("fingerprint");
  });

  it("keeps only the runtime, os and browser contexts", () => {
    const result = scrubEvent(buildEvent());

    expect(Object.keys(result.contexts ?? {}).sort()).toEqual(["browser", "os", "runtime"]);
  });

  it("keeps only the kind and time of breadcrumbs, never message or data", () => {
    const result = scrubEvent(buildEvent());

    expect(result.breadcrumbs).toEqual([
      { type: "http", category: "fetch", level: "info", timestamp: 1_700_000_001 },
    ]);
  });

  it("drops console and ui breadcrumbs from an event", () => {
    const result = scrubEvent(
      buildEvent({
        breadcrumbs: [
          { category: "console", message: "Failing row contains (山田太郎)" },
          { category: "ui.click", message: 'div > button[title="山田太郎"]' },
          { category: "navigation", message: "/members", timestamp: 1 },
        ],
      }),
    );

    expect(result.breadcrumbs).toEqual([{ category: "navigation", timestamp: 1 }]);
    expect(JSON.stringify(result)).not.toContain("山田太郎");
  });

  it("masks e-mail addresses and student numbers in every kept string", () => {
    const result = scrubEvent(buildEvent());

    expect(result.message).toBe("failed for member [student-number] ([email])");
    expect(result.transaction).toBe("GET /members/[student-number]");
    expect(result.tags).toEqual({ route: "/members/[student-number]", runtime: "node" });
    expect(result.exception?.values?.[0]?.value).toBe(
      "Cannot update [student-number]: [email] not found",
    );
    expect(JSON.stringify(result)).not.toMatch(/\b(?:1234567|7654321)\b|a\.b@example\.com/);
  });

  it("keeps the exception type, mechanism and stack frame positions but not frame variables or source", () => {
    const result = scrubEvent(buildEvent());

    const exception = result.exception?.values?.[0];
    expect(exception?.type).toBe("Error");
    expect(exception?.mechanism).toEqual({ type: "generic", handled: false });
    expect(exception?.stacktrace?.frames).toEqual([
      {
        filename: "app:///_next/static/chunks/app/page.js",
        function: "updateMember",
        lineno: 10,
        colno: 5,
        in_app: true,
      },
    ]);
  });

  it("keeps identifiers, release, environment and source map debug info", () => {
    const result = scrubEvent(buildEvent());

    expect(result).toMatchObject({
      event_id: "0123456789abcdef0123456789abcdef",
      timestamp: 1_700_000_000,
      platform: "javascript",
      level: "error",
      release: "abc123",
      environment: "production",
      debug_meta: { images: [{ type: "sourcemap", code_file: "page.js", debug_id: "d" }] },
    });
  });

  it("does not mutate the original event", () => {
    const event = buildEvent();
    const snapshot = JSON.parse(JSON.stringify(event));

    scrubEvent(event);

    expect(JSON.parse(JSON.stringify(event))).toEqual(snapshot);
  });

  it("copes with a minimal event", () => {
    expect(scrubEvent({ type: undefined, message: "boom" })).toEqual({ message: "boom" });
  });

  it("drops a request whose URL cannot be parsed and keeps its method", () => {
    const result = scrubEvent(buildEvent({ request: { url: "not a url", method: "GET" } }));

    expect(result.request).toEqual({ method: "GET" });
  });

  it("drops a request that has nothing left to keep", () => {
    const result = scrubEvent(buildEvent({ request: { data: { a: 1 } } }));

    expect(result).not.toHaveProperty("request");
  });

  it("keeps a logentry message but not its params", () => {
    const result = scrubEvent(
      buildEvent({ logentry: { message: "bad %s", params: ["1234567"] } }),
    );

    expect(result.logentry).toEqual({ message: "bad %s" });
  });
});

describe("scrubBreadcrumb", () => {
  it("drops a console breadcrumb that carries a serialized database error with row values", () => {
    const message = JSON.stringify({
      code: "23514",
      details: "Failing row contains (1, 山田太郎, remarks)",
    });

    expect(scrubBreadcrumb({ category: "console", level: "error", message })).toBeNull();
  });

  it("drops a ui.click breadcrumb whose message holds an element title", () => {
    const breadcrumb = {
      category: "ui.click",
      message: 'div > button[title="山田太郎"]',
    };

    expect(scrubBreadcrumb(breadcrumb)).toBeNull();
    expect(scrubBreadcrumb({ category: "ui.input", message: "input[name=memo]" })).toBeNull();
  });

  it("keeps only type, category, level and timestamp of a navigation breadcrumb", () => {
    const result = scrubBreadcrumb({
      type: "navigation",
      category: "navigation",
      level: "info",
      timestamp: 1_700_000_000,
      message: "to /members/1234567 for a.b@example.com",
      event_id: "abc",
      data: { from: "/a?email=a.b@example.com", to: "/b" },
    });

    expect(result).toEqual({
      type: "navigation",
      category: "navigation",
      level: "info",
      timestamp: 1_700_000_000,
    });
  });
});
