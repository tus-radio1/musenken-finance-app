import * as Sentry from "@sentry/nextjs";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { captureError, reportBoundaryError, reportError } from "@/lib/report-error";

vi.mock("@sentry/nextjs", () => ({ captureException: vi.fn() }));

const captureException = vi.mocked(Sentry.captureException);

beforeEach(() => {
  captureException.mockClear();
});

afterEach(() => {
  vi.restoreAllMocks();
});

function capturedError(): Error {
  return captureException.mock.calls[0]?.[0] as Error;
}

describe("reportError", () => {
  it("logs to the console and sends the error to Sentry", () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const error = new Error("db down");

    reportError(error, "loadLedger");

    expect(log).toHaveBeenCalledExactlyOnceWith("[loadLedger]", error);
    expect(captureException).toHaveBeenCalledExactlyOnceWith(error, {
      tags: { error_context: "loadLedger" },
    });
  });

  it("logs extra details to the console only", () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const error = new Error("db down");

    reportError(error, "loadHome", { userId: "u-1" });

    expect(log).toHaveBeenCalledExactlyOnceWith("[loadHome]", error, { userId: "u-1" });
    expect(captureException).toHaveBeenCalledExactlyOnceWith(error, {
      tags: { error_context: "loadHome" },
    });
  });

  it("wraps a plain error object using only its code and message", () => {
    vi.spyOn(console, "error").mockImplementation(() => {});

    reportError(
      {
        code: "23505",
        message: "duplicate key value",
        details: "Key (student_number)=(1234567) already exists.",
        hint: "a.b@example.com",
      },
      "createMember",
    );

    const error = capturedError();
    expect(error).toBeInstanceOf(Error);
    expect(error.message).toBe("createMember: 23505 duplicate key value");
    expect(error.message).not.toMatch(/1234567|example\.com/);
  });

  it("wraps a string error with the context", () => {
    vi.spyOn(console, "error").mockImplementation(() => {});

    reportError("timeout", "loadBudget");

    expect(capturedError().message).toBe("loadBudget: timeout");
  });

  it.each([null, undefined, 42, {}])("wraps an unusable error (%s) with a fixed message", (value) => {
    vi.spyOn(console, "error").mockImplementation(() => {});

    reportError(value, "loadBudget");

    expect(capturedError().message).toBe("loadBudget: unexpected failure");
  });
});

describe("captureError", () => {
  it("sends to Sentry without logging", () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const error = new Error("rpc failed");

    captureError(error, "updateMember RPC error");

    expect(log).not.toHaveBeenCalled();
    expect(captureException).toHaveBeenCalledExactlyOnceWith(error, {
      tags: { error_context: "updateMember RPC error" },
    });
  });
});

describe("reportBoundaryError", () => {
  it("logs and sends a client-side error that has no digest", () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const error = new Error("render failed");

    reportBoundaryError(error, "LedgerError");

    expect(log).toHaveBeenCalledExactlyOnceWith("[LedgerError]", error);
    expect(captureException).toHaveBeenCalledExactlyOnceWith(error, {
      tags: { error_context: "LedgerError" },
    });
  });

  it("only logs an error with a digest, because the server already reported it", () => {
    const log = vi.spyOn(console, "error").mockImplementation(() => {});
    const error = Object.assign(new Error("An error occurred in the Server Components render."), {
      digest: "1234567890",
    });

    reportBoundaryError(error, "LedgerError");

    expect(log).toHaveBeenCalledExactlyOnceWith("[LedgerError]", error);
    expect(captureException).not.toHaveBeenCalled();
  });
});
