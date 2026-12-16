import { act, fireEvent, render, screen, waitForElementToBeRemoved } from "@testing-library/react";
import { I18nextProvider } from "react-i18next";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createI18n } from "@localcamera/shared/i18n";
import { createAppStore } from "@/store";
import { Toolbar } from "./Toolbar";

const setCameraValuesMock = vi.hoisted(() => vi.fn().mockResolvedValue(true));
vi.mock("@/features/camera/camera-api", () => ({ setCameraValues: setCameraValuesMock }));

describe("Toolbar", () => {
  let store: ReturnType<typeof createAppStore>;
  let i18n: Awaited<ReturnType<typeof createI18n>>;
  beforeEach(async () => {
    setCameraValuesMock.mockClear();
    store = createAppStore();
    i18n = await createI18n("en");
  });
  afterEach(() => vi.useRealTimers());
  const mount = () => render(<I18nextProvider i18n={i18n}><Toolbar store={store} /></I18nextProvider>);

  it("sends per-camera mirror/rotation SET and reflects mirror from STATE", () => {
    mount();
    const mirror = screen.getByRole("button", { name: "Mirror" });
    expect(mirror).toHaveAttribute("aria-pressed", "false");
    fireEvent.click(mirror);
    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "presentation.mirror.back", value: true }], store);
    fireEvent.click(screen.getByRole("button", { name: "Rotate 90°" }));
    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "presentation.rotation.back", value: 90 }], store);

    act(() => store.getState().applyCameraState({
      rev: 1,
      camera: { mode: "single", active: "back" },
      video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8_000 },
      presentation: { mirror: { back: true, front: false }, rotation: { back: 0, front: 0 } },
      audio: { enabled: false, gain: 1 },
    }));
    expect(mirror).toHaveAttribute("aria-pressed", "true");
  });

  it("toggles fullscreen, exits fullscreen on Escape from its tooltip, and exposes disabled reasons", async () => {
    mount();
    fireEvent.click(screen.getByRole("button", { name: "Preview fullscreen" }));
    expect(screen.queryByRole("button", { name: "Swap main and thumbnail" })).toBeNull();
    expect(store.getState().ui.fullscreen).toBe(true);
    const mirror = screen.getByRole("button", { name: "Mirror" });
    fireEvent.focus(mirror);
    expect(await screen.findByRole("tooltip", {}, { timeout: 1000 })).toHaveTextContent("Mirror (M)");
    const escape = new KeyboardEvent("keydown", { key: "Escape", bubbles: true, cancelable: true });
    mirror.dispatchEvent(escape);
    expect(store.getState().ui.fullscreen).toBe(false);
    await waitForElementToBeRemoved(() => screen.queryByRole("tooltip"), { timeout: 1000 });
    expect(await screen.findByRole("button", { name: "Preview fullscreen" })).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: "Preview fullscreen" }));
    expect(screen.queryByRole("button", { name: "Swap main and thumbnail" })).toBeNull();
    for (const [label, reason] of [["Switch camera", "Available in phase 6."], ["Mute microphone", "Connect the phone to adjust."]]) {
      const button = screen.getByRole("button", { name: label });
      expect(button).toBeDisabled();
      const wrapper = button.parentElement!;
      fireEvent.focus(wrapper);
      const tooltip = await screen.findByRole("tooltip", {}, { timeout: 1000 });
      expect(tooltip.textContent).toContain(reason);
      fireEvent.blur(wrapper);
    }
  });

  it("auto-hides only in fullscreen and restores on mouse/focus, cleaning timer", () => {
    vi.useFakeTimers();
    const view = mount();
    const toolbar = screen.getByTestId("preview-toolbar");
    act(() => { store.getState().setFullscreen(true); });
    act(() => vi.advanceTimersByTime(3000));
    expect(toolbar).toHaveClass("opacity-0");
    const mirror = screen.getByRole("button", { name: "Mirror" });
    act(() => mirror.focus());
    expect(toolbar).toHaveClass("opacity-100");
    act(() => vi.advanceTimersByTime(5000));
    expect(toolbar).toHaveClass("opacity-100");
    act(() => mirror.blur());
    act(() => vi.advanceTimersByTime(3000));
    expect(toolbar).toHaveClass("opacity-0");
    fireEvent.mouseMove(toolbar);
    expect(toolbar).toHaveClass("opacity-100");
    act(() => store.getState().setFullscreen(false));
    act(() => vi.advanceTimersByTime(5000));
    expect(toolbar).toHaveClass("opacity-100");
    view.unmount();
    expect(vi.getTimerCount()).toBe(0);
  });
});
