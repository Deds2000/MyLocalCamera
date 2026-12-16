import { act, render } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createAppStore } from "@/store";
import type { StoreApi } from "zustand";
import type { AppStore } from "@/store";
import { useShortcuts } from "@/hooks/useShortcuts";

const setCameraValuesMock = vi.hoisted(() => vi.fn().mockResolvedValue(true));
vi.mock("@/features/camera/camera-api", () => ({ setCameraValues: setCameraValuesMock }));

function Harness({ store }: { store: StoreApi<AppStore> }) {
  useShortcuts(store);
  return null;
}

function press(key: string, target: EventTarget = window, init: KeyboardEventInit = {}) {
  const event = new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...init });
  target.dispatchEvent(event);
  return event;
}

describe("useShortcuts", () => {
  let isolated: ReturnType<typeof createAppStore>;

  beforeEach(() => {
    setCameraValuesMock.mockClear();
    isolated = createAppStore();
    isolated.setState({ connection: { ...isolated.getState().connection, state: "connected" } });
  });

  it.each(["waiting", "connecting", "reconnecting", "error"] as const)(
    "does not send mirror/rotation SET while %s",
    (state) => {
      isolated.setState({ connection: { ...isolated.getState().connection, state } });
      const view = render(<Harness store={isolated} />);
      act(() => {
        press("m");
        press("r");
      });
      expect(setCameraValuesMock).not.toHaveBeenCalled();
      view.unmount();
    },
  );

  it("sends mirror/rotation SET and toggles fullscreen; Esc only exits fullscreen", () => {
    const view = render(<Harness store={isolated} />);
    act(() => {
      press("Escape");
      expect(isolated.getState().ui.fullscreen).toBe(false);
      press("m");
      press("r");
      press("f");
    });
    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "presentation.mirror.back", value: true }], isolated);
    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "presentation.rotation.back", value: 90 }], isolated);
    expect(isolated.getState().ui.fullscreen).toBe(true);
    act(() => press("Escape"));
    expect(isolated.getState().ui.fullscreen).toBe(false);
    view.unmount();
  });

  it("ignores disabled, modified, editable, and unsupported shortcuts", () => {
    const { container, unmount } = render(
      <>
        <Harness store={isolated} />
        <input data-testid="input" />
        <textarea data-testid="textarea" />
        <select data-testid="select" />
        <div contentEditable suppressContentEditableWarning>
          <span data-testid="editable-child">text</span>
        </div>
      </>,
    );
    for (const selector of ["input", "textarea", "select", "editable-child"]) {
      const target = container.querySelector<HTMLElement>(`[data-testid="${selector}"]`)!;
      const focusTarget = selector === "editable-child" ? target.parentElement! : target;
      focusTarget.focus();
      expect(document.activeElement).toBe(focusTarget);
      act(() => {
        press("m", target);
        press("r", target);
        press("f", target);
      });
      expect(setCameraValuesMock).not.toHaveBeenCalled();
      expect(isolated.getState().ui.fullscreen).toBe(false);
    }
    act(() => {
      press("c");
      press("s");
      press("m", window, { shiftKey: true });
      press("m", window, { ctrlKey: true });
      press("r", window, { metaKey: true });
      press("f", window, { altKey: true });
    });
    expect(setCameraValuesMock).not.toHaveBeenCalled();
    expect(isolated.getState().ui.fullscreen).toBe(false);
    unmount();
  });

  it("selects sidebar tabs with Ctrl+1…4 and Ctrl+, but not from editable fields", () => {
    const { container, unmount } = render(
      <>
        <Harness store={isolated} />
        <input data-testid="tab-shortcut-input" />
      </>,
    );

    act(() => {
      press("2", window, { ctrlKey: true });
      expect(isolated.getState().ui.activeTab).toBe("camera");
      press("3", window, { ctrlKey: true });
      expect(isolated.getState().ui.activeTab).toBe("audio");
      press("4", window, { ctrlKey: true });
      expect(isolated.getState().ui.activeTab).toBe("settings");
      press(",", window, { ctrlKey: true });
      press("1", window, { ctrlKey: true });
    });
    expect(isolated.getState().ui.activeTab).toBe("connection");

    const input = container.querySelector<HTMLInputElement>("[data-testid='tab-shortcut-input']")!;
    input.focus();
    act(() => press("2", input, { ctrlKey: true }));
    expect(isolated.getState().ui.activeTab).toBe("connection");
    unmount();
  });

  it("does not override prevented or repeated keydown events", () => {
    const view = render(<Harness store={isolated} />);
    act(() => {
      const prevented = new KeyboardEvent("keydown", { key: "m", bubbles: true, cancelable: true });
      prevented.preventDefault();
      window.dispatchEvent(prevented);
    });
    expect(setCameraValuesMock).not.toHaveBeenCalled();
    act(() => press("m", window, { repeat: true }));
    expect(setCameraValuesMock).not.toHaveBeenCalled();
    view.unmount();
  });

  it("removes the keydown listener on unmount", () => {
    const view = render(<Harness store={isolated} />);
    view.unmount();
    act(() => press("m"));
    expect(setCameraValuesMock).not.toHaveBeenCalled();
  });
});
