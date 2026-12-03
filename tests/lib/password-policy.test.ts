import { describe, expect, it } from "vitest";
import {
  CLEARED_PASSWORD_FLAGS,
  INITIAL_PASSWORD_VALID_DAYS,
  REISSUED_PASSWORD_VALID_DAYS,
  buildTempPasswordFlags,
  computeTempPasswordExpiry,
  evaluatePasswordChangeState,
  formatTempPasswordExpiry,
  isPasswordChangeAllowedPath,
} from "@/lib/password-policy";

const NOW = new Date("2026-12-03T03:00:00.000Z");
const EXPIRES_AT = "2026-12-17T03:00:00.000Z";

describe("computeTempPasswordExpiry", () => {
  it("adds the initial validity period (14 days)", () => {
    expect(computeTempPasswordExpiry(NOW, INITIAL_PASSWORD_VALID_DAYS)).toBe(EXPIRES_AT);
  });

  it("adds the reissue validity period (7 days)", () => {
    expect(computeTempPasswordExpiry(NOW, REISSUED_PASSWORD_VALID_DAYS)).toBe(
      "2026-12-10T03:00:00.000Z",
    );
  });

  it("returns now for zero days", () => {
    expect(computeTempPasswordExpiry(NOW, 0)).toBe(NOW.toISOString());
  });
});

describe("buildTempPasswordFlags", () => {
  it("sets both flags with the computed expiry", () => {
    expect(buildTempPasswordFlags(NOW, INITIAL_PASSWORD_VALID_DAYS)).toEqual({
      must_change_password: true,
      temp_password_expires_at: EXPIRES_AT,
    });
  });

  it("clears both keys with null so GoTrue removes them", () => {
    expect(CLEARED_PASSWORD_FLAGS).toEqual({
      must_change_password: null,
      temp_password_expires_at: null,
    });
  });
});

describe("evaluatePasswordChangeState", () => {
  it("returns must_change before the expiry", () => {
    const state = evaluatePasswordChangeState(
      { must_change_password: true, temp_password_expires_at: EXPIRES_AT },
      NOW,
    );
    expect(state).toEqual({ status: "must_change", expiresAt: EXPIRES_AT });
  });

  it("returns must_change one millisecond before the expiry", () => {
    const justBefore = new Date(new Date(EXPIRES_AT).getTime() - 1);
    const state = evaluatePasswordChangeState(
      { must_change_password: true, temp_password_expires_at: EXPIRES_AT },
      justBefore,
    );
    expect(state.status).toBe("must_change");
  });

  it("treats exactly the expiry instant as expired", () => {
    const state = evaluatePasswordChangeState(
      { must_change_password: true, temp_password_expires_at: EXPIRES_AT },
      new Date(EXPIRES_AT),
    );
    expect(state).toEqual({ status: "expired", expiresAt: EXPIRES_AT });
  });

  it("returns expired after the expiry", () => {
    const state = evaluatePasswordChangeState(
      { must_change_password: true, temp_password_expires_at: EXPIRES_AT },
      new Date("2026-12-18T00:00:00.000Z"),
    );
    expect(state.status).toBe("expired");
  });

  it("normalizes an expiry written with a +09:00 offset", () => {
    const state = evaluatePasswordChangeState(
      {
        must_change_password: true,
        temp_password_expires_at: "2026-12-28T23:59:59+09:00",
      },
      NOW,
    );
    expect(state).toEqual({
      status: "must_change",
      expiresAt: "2026-12-28T14:59:59.000Z",
    });
  });

  it.each([
    ["null metadata", null],
    ["undefined metadata", undefined],
    ["empty metadata", {}],
    ["flag false", { must_change_password: false, temp_password_expires_at: EXPIRES_AT }],
    ["flag as string", { must_change_password: "true", temp_password_expires_at: EXPIRES_AT }],
    ["only an expiry", { temp_password_expires_at: "2000-01-01T00:00:00Z" }],
  ])("returns ok when not flagged (%s)", (_label, metadata) => {
    expect(evaluatePasswordChangeState(metadata, NOW)).toEqual({ status: "ok" });
  });

  it.each([
    ["missing expiry", { must_change_password: true }],
    ["null expiry", { must_change_password: true, temp_password_expires_at: null }],
    ["empty expiry", { must_change_password: true, temp_password_expires_at: "" }],
    ["unparseable expiry", { must_change_password: true, temp_password_expires_at: "not-a-date" }],
    ["numeric expiry", { must_change_password: true, temp_password_expires_at: 1798761599000 }],
  ])("fails closed as expired when flagged with a %s", (_label, metadata) => {
    expect(evaluatePasswordChangeState(metadata, NOW)).toEqual({
      status: "expired",
      expiresAt: null,
    });
  });
});

describe("isPasswordChangeAllowedPath", () => {
  it.each(["/settings", "/settings/"])("allows %s", (path) => {
    expect(isPasswordChangeAllowedPath(path)).toBe(true);
  });

  it.each(["/", "/settingsx", "/members/manage", "/api/receipts", "/login"])(
    "rejects %s",
    (path) => {
      expect(isPasswordChangeAllowedPath(path)).toBe(false);
    },
  );
});

describe("formatTempPasswordExpiry", () => {
  it("formats the expiry in JST", () => {
    expect(formatTempPasswordExpiry("2026-12-28T14:59:59.000Z")).toBe("2026/12/28 23:59");
  });

  it("crosses the date boundary into JST", () => {
    expect(formatTempPasswordExpiry("2026-12-16T15:30:00.000Z")).toBe("2026/12/17 00:30");
  });

  it.each([null, undefined, "", "not-a-date"])("returns an empty string for %s", (value) => {
    expect(formatTempPasswordExpiry(value)).toBe("");
  });
});
