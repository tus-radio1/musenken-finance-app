// @vitest-environment jsdom
import { createElement } from "react";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import {
  Combobox,
  filterComboboxOptions,
  type ComboboxOption,
} from "@/components/ui/combobox";

const OPTIONS: ComboboxOption[] = [
  { value: "acct", label: "会計" },
  { value: "u1", label: "山田太郎" },
  { value: "u2", label: "佐藤花子" },
  { value: "u3", label: "Alice Smith" },
  { value: "u4", label: "会田一郎" },
];

beforeAll(() => {
  // jsdom に無い API を cmdk / Radix 用に補う
  globalThis.ResizeObserver ??= class {
    observe() {}
    unobserve() {}
    disconnect() {}
  };
  Element.prototype.scrollIntoView ??= () => {};
  Element.prototype.hasPointerCapture ??= () => false;
  Element.prototype.releasePointerCapture ??= () => {};
});

afterEach(() => cleanup());

function renderCombobox(overrides: Partial<Parameters<typeof Combobox>[0]> = {}) {
  const onValueChange = vi.fn();
  render(
    createElement(Combobox, {
      options: OPTIONS,
      value: undefined,
      onValueChange,
      placeholder: "申請者を選択",
      "aria-label": "申請者",
      ...overrides,
    }),
  );
  return { onValueChange };
}

function openCombobox(): HTMLInputElement {
  fireEvent.click(screen.getByRole("combobox", { name: "申請者" }));
  return screen.getByPlaceholderText("名前で検索") as HTMLInputElement;
}

const optionLabels = () => screen.queryAllByRole("option").map((o) => o.textContent);

describe("filterComboboxOptions", () => {
  it("returns every option in order for an empty or blank query", () => {
    expect(filterComboboxOptions(OPTIONS, "")).toEqual(OPTIONS);
    expect(filterComboboxOptions(OPTIONS, "  ")).toEqual(OPTIONS);
  });

  it("matches by case-insensitive substring and keeps the original order", () => {
    expect(filterComboboxOptions(OPTIONS, "ALICE").map((o) => o.value)).toEqual(["u3"]);
    expect(filterComboboxOptions(OPTIONS, "会").map((o) => o.value)).toEqual(["acct", "u4"]);
  });

  it("ignores full-width / half-width differences (NFKC)", () => {
    const kana: ComboboxOption[] = [{ value: "k1", label: "ヤマダ" }, ...OPTIONS];
    expect(filterComboboxOptions(OPTIONS, "ＡＬＩＣＥ").map((o) => o.value)).toEqual(["u3"]);
    expect(filterComboboxOptions(kana, "ﾔﾏﾀﾞ").map((o) => o.value)).toEqual(["k1"]);
    expect(filterComboboxOptions(kana, "ヤマ").map((o) => o.value)).toEqual(["k1"]);
  });

  it("returns an empty list when nothing matches", () => {
    expect(filterComboboxOptions(OPTIONS, "存在しない")).toEqual([]);
  });
});

describe("Combobox", () => {
  it("shows the placeholder on the trigger when nothing is selected", () => {
    renderCombobox();

    const trigger = screen.getByRole("combobox", { name: "申請者" });
    expect(trigger.textContent).toContain("申請者を選択");
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
  });

  it("shows the selected label on the trigger", () => {
    renderCombobox({ value: "u2" });

    expect(screen.getByRole("combobox", { name: "申請者" }).textContent).toContain("佐藤花子");
  });

  it("lists all options with 会計 first when opened", () => {
    renderCombobox();

    openCombobox();

    expect(optionLabels()).toEqual(["会計", "山田太郎", "佐藤花子", "Alice Smith", "会田一郎"]);
    // 開いている間は modal のためトリガーが aria-hidden になる
    expect(
      screen.getByRole("combobox", { name: "申請者", hidden: true }).getAttribute("aria-expanded"),
    ).toBe("true");
  });

  it("filters by substring and keeps 会計 first among the matches", () => {
    renderCombobox();
    const input = openCombobox();

    fireEvent.change(input, { target: { value: "会" } });

    expect(optionLabels()).toEqual(["会計", "会田一郎"]);
  });

  it("filters case-insensitively", () => {
    renderCombobox();
    const input = openCombobox();

    fireEvent.change(input, { target: { value: "alice" } });

    expect(optionLabels()).toEqual(["Alice Smith"]);
  });

  it("shows the empty state when nothing matches", () => {
    renderCombobox();
    const input = openCombobox();

    fireEvent.change(input, { target: { value: "該当なし" } });

    expect(optionLabels()).toEqual([]);
    expect(screen.getByText("該当する部員がいません")).toBeTruthy();
  });

  it("calls onValueChange with the option value and closes when an option is clicked", () => {
    const { onValueChange } = renderCombobox();
    openCombobox();

    fireEvent.click(screen.getByRole("option", { name: "佐藤花子" }));

    expect(onValueChange).toHaveBeenCalledTimes(1);
    expect(onValueChange).toHaveBeenCalledWith("u2");
    expect(screen.queryByPlaceholderText("名前で検索")).toBeNull();
  });

  it("selects the highlighted option when Enter is pressed outside IME composition", () => {
    const { onValueChange } = renderCombobox();
    const input = openCombobox();

    const notPrevented = fireEvent.keyDown(input, { key: "Enter", keyCode: 13 });

    expect(onValueChange).toHaveBeenCalledWith("acct");
    // Enter は preventDefault されるため、包含するフォームは送信されない
    expect(notPrevented).toBe(false);
  });

  it("highlights the current selection on open so Enter keeps the value", () => {
    const { onValueChange } = renderCombobox({ value: "u2" });
    const input = openCombobox();

    fireEvent.keyDown(input, { key: "Enter", keyCode: 13 });

    expect(onValueChange).not.toHaveBeenCalledWith("acct");
    expect(onValueChange).toHaveBeenCalledWith("u2");
  });

  it("gives the search box and the list Japanese accessible names", () => {
    renderCombobox();
    openCombobox();

    expect(screen.getByRole("combobox", { name: "名前で検索" })).toBeTruthy();
    expect(screen.getByRole("listbox", { name: "候補" })).toBeTruthy();
  });

  it("does not select an option when Enter confirms an IME conversion", () => {
    const { onValueChange } = renderCombobox();
    const input = openCombobox();
    fireEvent.change(input, { target: { value: "やまだ" } });

    const notPrevented = fireEvent.keyDown(input, {
      key: "Enter",
      keyCode: 229,
      isComposing: true,
    });

    expect(onValueChange).not.toHaveBeenCalled();
    // 変換確定の Enter を横取りしない
    expect(notPrevented).toBe(true);
    expect(screen.getByPlaceholderText("名前で検索")).toBeTruthy();
  });

  it("does not select an option for the legacy keyCode 229 Enter without isComposing", () => {
    const { onValueChange } = renderCombobox();
    const input = openCombobox();

    fireEvent.keyDown(input, { key: "Enter", keyCode: 229 });

    expect(onValueChange).not.toHaveBeenCalled();
  });

  it("forwards id and aria attributes to the trigger and respects disabled", () => {
    renderCombobox({ id: "applicant", "aria-invalid": true, disabled: true });

    const trigger = screen.getByRole("combobox", { name: "申請者" });
    expect(trigger.id).toBe("applicant");
    expect(trigger.getAttribute("aria-invalid")).toBe("true");
    expect((trigger as HTMLButtonElement).disabled).toBe(true);
  });

  it("selects an option whose value is an empty string", () => {
    const { onValueChange } = renderCombobox({
      options: [{ value: "", label: "すべて" }, ...OPTIONS],
      value: "",
    });
    expect(screen.getByRole("combobox", { name: "申請者" }).textContent).toContain("すべて");
    openCombobox();

    fireEvent.click(screen.getByRole("option", { name: "会計" }));

    expect(onValueChange).toHaveBeenCalledWith("acct");
  });
});
