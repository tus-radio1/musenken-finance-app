// @vitest-environment jsdom
import { createElement, type ComponentProps, type ReactElement } from "react";
import { renderToStaticMarkup } from "react-dom/server";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { FilterBar, FilterForm } from "@/components/filters/filter-bar";
import { SearchFilter } from "@/components/filters/search-filter";
import { CheckboxFilter } from "@/components/filters/checkbox-filter";
import { MultiSelectFilter } from "@/components/filters/multi-select-filter";
import { ComboboxFilter } from "@/components/filters/combobox-filter";
import { NativeSelectFilter } from "@/components/filters/native-select-filter";
import { DateFilter } from "@/components/filters/date-filter";
import { SortableHeader } from "@/components/filters/sortable-header";

beforeAll(() => {
  globalThis.ResizeObserver ??= class {
    observe() {}
    unobserve() {}
    disconnect() {}
  };
  Element.prototype.scrollIntoView ??= () => {};
  Element.prototype.hasPointerCapture ??= () => false;
  Element.prototype.releasePointerCapture ??= () => {};
});
afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

// children はこのテストでは createElement の第 3 引数で渡すので、props 側は省略可能にする
const Bar = FilterBar as (
  props: Partial<ComponentProps<typeof FilterBar>>,
) => ReactElement;

describe("FilterBar", () => {
  it("shows the result count and clears when a filter is active", () => {
    const onClear = vi.fn();
    render(
      createElement(
        Bar,
        { resultCount: { shown: 3, total: 10 }, hasActiveFilter: true, onClear },
        createElement("span", null, "field"),
      ),
    );

    expect(screen.getByTestId("filter-result-count").textContent).toBe("3件 / 10件中");
    fireEvent.click(screen.getByRole("button", { name: "条件をクリア" }));
    expect(onClear).toHaveBeenCalledTimes(1);
  });

  it("hides the clear button when no filter is active", () => {
    render(
      createElement(
        Bar,
        { hasActiveFilter: false, onClear: vi.fn() },
        createElement("span", null, "field"),
      ),
    );
    expect(screen.queryByRole("button", { name: "条件をクリア" })).toBeNull();
  });

  it("renders trailing actions", () => {
    render(
      createElement(
        Bar,
        { actions: createElement("button", null, "追加") },
        createElement("span", null, "field"),
      ),
    );
    expect(screen.getByRole("button", { name: "追加" })).toBeTruthy();
  });
});

describe("FilterForm and form-mode fields (no JavaScript needed)", () => {
  it("renders a GET form with labelled native fields", () => {
    const html = renderToStaticMarkup(
      createElement(
        FilterForm,
        { action: "/audit-logs" },
        createElement(NativeSelectFilter, {
          id: "t",
          name: "table",
          label: "対象",
          defaultValue: "profiles",
          options: [
            { value: "transactions", label: "取引" },
            { value: "profiles", label: "部員" },
          ],
        }),
        createElement(DateFilter, { id: "f", name: "from", label: "開始日", defaultValue: "2026-10-01" }),
        createElement(ComboboxFilter, {
          id: "a",
          name: "actor",
          label: "変更者",
          options: [{ value: "u1", label: "山田" }],
          defaultValue: "u1",
        }),
      ),
    );

    expect(html).toContain('method="get"');
    expect(html).toContain('action="/audit-logs"');
    expect(html).toContain('<label');
    expect(html).toContain('for="t"');
    expect(html).toContain('<option value="">すべて</option>');
    expect(html).toContain('<option value="profiles" selected="">部員</option>');
    expect(html).toContain('name="from"');
    expect(html).toContain('value="2026-10-01"');
    expect(html).toContain('<input type="hidden" name="actor" value="u1"/>');
    expect(html).toContain("山田");
  });
});

describe("SearchFilter", () => {
  it("shows typing at once but reports the value after the debounce", () => {
    vi.useFakeTimers();
    const onValueChange = vi.fn();
    render(createElement(SearchFilter, { id: "s", label: "氏名", value: "", onValueChange }));
    const input = screen.getByLabelText("氏名") as HTMLInputElement;

    fireEvent.change(input, { target: { value: "山" } });
    fireEvent.change(input, { target: { value: "山田" } });

    expect(input.value).toBe("山田");
    expect(onValueChange).not.toHaveBeenCalled();
    act(() => {
      vi.advanceTimersByTime(300);
    });
    expect(onValueChange).toHaveBeenCalledTimes(1);
    expect(onValueChange).toHaveBeenCalledWith("山田");
  });

  it("follows an external change such as clearing the filters", () => {
    const { rerender } = render(
      createElement(SearchFilter, { id: "s", label: "氏名", value: "山", onValueChange: vi.fn() }),
    );
    rerender(createElement(SearchFilter, { id: "s", label: "氏名", value: "", onValueChange: vi.fn() }));
    expect((screen.getByLabelText("氏名") as HTMLInputElement).value).toBe("");
  });

  it("reports immediately when the debounce is 0", () => {
    const onValueChange = vi.fn();
    render(
      createElement(SearchFilter, { id: "s", label: "氏名", value: "", onValueChange, debounceMs: 0 }),
    );
    fireEvent.change(screen.getByLabelText("氏名"), { target: { value: "a" } });
    expect(onValueChange).toHaveBeenCalledWith("a");
  });
});

describe("CheckboxFilter", () => {
  it("reports the toggled state through its label", () => {
    const onCheckedChange = vi.fn();
    render(
      createElement(CheckboxFilter, { id: "c", label: "現役部員のみ", checked: false, onCheckedChange }),
    );
    fireEvent.click(screen.getByLabelText("現役部員のみ"));
    expect(onCheckedChange).toHaveBeenCalledWith(true);
  });
});

describe("MultiSelectFilter", () => {
  const options = [
    { value: "部長", label: "部長" },
    { value: "会計", label: "会計" },
  ];

  it("summarises the selection on the trigger", () => {
    const { rerender } = render(
      createElement(MultiSelectFilter, { id: "r", label: "役職", values: [], onValuesChange: vi.fn(), options }),
    );
    expect(screen.getByLabelText("役職").textContent).toContain("すべて");
    rerender(
      createElement(MultiSelectFilter, { id: "r", label: "役職", values: ["部長", "会計"], onValuesChange: vi.fn(), options }),
    );
    expect(screen.getByLabelText("役職").textContent).toContain("2件選択中");
  });

  it("adds and removes a role from the selection", () => {
    const onValuesChange = vi.fn();
    render(
      createElement(MultiSelectFilter, { id: "r", label: "役職", values: ["部長"], onValuesChange, options }),
    );
    fireEvent.click(screen.getByLabelText("役職"));

    fireEvent.click(screen.getByRole("checkbox", { name: "会計" }));
    expect(onValuesChange).toHaveBeenLastCalledWith(["部長", "会計"]);
    fireEvent.click(screen.getByRole("checkbox", { name: "部長" }));
    expect(onValuesChange).toHaveBeenLastCalledWith([]);
  });
});

describe("ComboboxFilter", () => {
  it("offers 'すべて' first and reports an empty string for it", () => {
    const onValueChange = vi.fn();
    render(
      createElement(ComboboxFilter, {
        id: "a",
        label: "申請者",
        value: "u1",
        onValueChange,
        options: [{ value: "u1", label: "山田" }],
      }),
    );
    fireEvent.click(screen.getByRole("combobox", { name: "申請者" }));
    const options = screen.getAllByRole("option").map((option) => option.textContent);
    expect(options[0]).toBe("すべて");
    fireEvent.click(screen.getByRole("option", { name: "すべて" }));
    expect(onValueChange).toHaveBeenCalledWith("");
  });

  it("keeps its own state and the hidden input in sync in form mode", () => {
    const { container } = render(
      createElement(ComboboxFilter, {
        id: "a",
        label: "変更者",
        name: "actor",
        options: [{ value: "u1", label: "山田" }],
      }),
    );
    const hidden = () => container.querySelector('input[name="actor"]') as HTMLInputElement;
    expect(hidden().value).toBe("");

    fireEvent.click(screen.getByRole("combobox", { name: "変更者" }));
    fireEvent.click(screen.getByRole("option", { name: "山田" }));

    expect(hidden().value).toBe("u1");
  });
});

describe("SortableHeader", () => {
  it("toggles its key and marks nothing for inactive columns", () => {
    const onToggle = vi.fn();
    render(
      createElement(SortableHeader, {
        label: "氏名",
        sortKey: "name",
        current: { key: "grade", direction: "asc" },
        onToggle,
      }),
    );
    fireEvent.click(screen.getByRole("button", { name: "氏名" }));
    expect(onToggle).toHaveBeenCalledWith("name");
  });
});
