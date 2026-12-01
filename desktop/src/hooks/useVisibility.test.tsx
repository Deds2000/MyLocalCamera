import { act, render } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { useVisibility } from "./useVisibility";

const visibilityMocks = vi.hoisted(() => ({
  pause: vi.fn<() => Promise<void>>(async () => undefined),
  resume: vi.fn(async () => undefined),
  report: vi.fn(),
}));

const windowMocks = vi.hoisted(() => ({
  minimized: false,
  isMinimized: vi.fn(async () => windowMocks.minimized),
  onResized: vi.fn(),
  resize: undefined as (() => void) | undefined,
  unlisten: vi.fn(),
}));

vi.mock("@/lib/preview-player", () => ({
  pauseActivePreview: visibilityMocks.pause,
  resumeActivePreview: visibilityMocks.resume,
  reportActivePreviewError: visibilityMocks.report,
}));

vi.mock("@tauri-apps/api/window", () => ({
  getCurrentWindow: () => ({
    isMinimized: windowMocks.isMinimized,
    onResized: (callback: () => void) => {
      windowMocks.resize = callback;
      return windowMocks.onResized(callback);
    },
  }),
}));

function Harness() {
  useVisibility();
  return null;
}

async function change(state: "hidden" | "visible") {
  await act(async () => {
    Object.defineProperty(document, "visibilityState", { configurable: true, value: state });
    document.dispatchEvent(new Event("visibilitychange"));
    await Promise.resolve();
  });
}

async function flushMicrotasks() {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

describe("useVisibility", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    Object.defineProperty(window, "__TAURI_INTERNALS__", {
      configurable: true,
      value: {},
    });
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "visible" });
    windowMocks.minimized = false;
    windowMocks.resize = undefined;
    windowMocks.onResized.mockImplementation(async () => windowMocks.unlisten);
    windowMocks.isMinimized.mockImplementation(async () => windowMocks.minimized);
  });

  it("makes repeated hidden/visible transitions idempotent through the player", async () => {
    const view = render(<Harness />);
    await change("hidden");
    await change("hidden");
    await change("visible");
    await change("visible");
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    expect(visibilityMocks.resume).toHaveBeenCalledOnce();
    view.unmount();
  });

  it("synchronizes an initially hidden document", () => {
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "hidden" });
    const view = render(<Harness />);
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    view.unmount();
  });

  it("keeps document visibility behavior outside Tauri", async () => {
    Reflect.deleteProperty(window, "__TAURI_INTERNALS__");
    const view = render(<Harness />);
    await change("hidden");
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    expect(windowMocks.isMinimized).not.toHaveBeenCalled();
    expect(windowMocks.onResized).not.toHaveBeenCalled();
    view.unmount();
  });

  it("reports a rejected transition through the preview error path", async () => {
    visibilityMocks.pause.mockRejectedValueOnce(new Error("transport failure"));
    const view = render(<Harness />);
    await change("hidden");
    expect(visibilityMocks.report).toHaveBeenCalledOnce();
    view.unmount();
  });

  it("retries a visible transition after resume rejects", async () => {
    Object.defineProperty(document, "visibilityState", { configurable: true, value: "hidden" });
    visibilityMocks.pause.mockResolvedValueOnce(undefined);
    visibilityMocks.resume
      .mockRejectedValueOnce(new Error("transport failure"))
      .mockResolvedValueOnce(undefined);
    const view = render(<Harness />);
    await act(async () => {
      await Promise.resolve();
    });

    await change("visible");
    expect(visibilityMocks.resume).toHaveBeenCalledOnce();
    expect(visibilityMocks.report).toHaveBeenCalledOnce();

    await change("visible");
    expect(visibilityMocks.resume).toHaveBeenCalledTimes(2);
    view.unmount();
  });

  it("pauses when the window is initially minimized", async () => {
    windowMocks.minimized = true;
    const view = render(<Harness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    expect(visibilityMocks.resume).not.toHaveBeenCalled();
    view.unmount();
  });

  it("resumes after a resize reports that the window was restored", async () => {
    const view = render(<Harness />);
    await act(async () => {
      await Promise.resolve();
    });
    windowMocks.minimized = true;
    await act(async () => {
      windowMocks.resize?.();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();

    windowMocks.minimized = false;
    await act(async () => {
      windowMocks.resize?.();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(visibilityMocks.resume).toHaveBeenCalledOnce();
    view.unmount();
  });

  it("does not resume on document visibility while minimized, and restores only after resize", async () => {
    windowMocks.minimized = true;
    const view = render(<Harness />);
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();

    await change("hidden");
    await change("visible");
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    expect(visibilityMocks.resume).not.toHaveBeenCalled();

    windowMocks.minimized = false;
    await act(async () => {
      windowMocks.resize?.();
      await Promise.resolve();
      await Promise.resolve();
    });
    expect(visibilityMocks.resume).toHaveBeenCalledOnce();
    view.unmount();
  });

  it("unlistens on unmount even when resize registration resolves late", async () => {
    let resolveRegistration!: (unlisten: () => void) => void;
    windowMocks.onResized.mockImplementation(
      () => new Promise((resolve) => { resolveRegistration = resolve; }),
    );
    const view = render(<Harness />);
    view.unmount();
    await act(async () => {
      resolveRegistration(windowMocks.unlisten);
      await Promise.resolve();
    });
    expect(windowMocks.unlisten).toHaveBeenCalledOnce();
  });

  it("waits for resize registration before taking the minimized snapshot", async () => {
    let resolveRegistration!: (unlisten: () => void) => void;
    windowMocks.onResized.mockImplementation(
      () => new Promise((resolve) => { resolveRegistration = resolve; }),
    );
    const view = render(<Harness />);
    expect(windowMocks.onResized).toHaveBeenCalledOnce();
    expect(windowMocks.isMinimized).not.toHaveBeenCalled();

    windowMocks.minimized = true;
    await act(async () => {
      resolveRegistration(windowMocks.unlisten);
      await flushMicrotasks();
    });

    expect(windowMocks.isMinimized).toHaveBeenCalledOnce();
    expect(windowMocks.onResized.mock.invocationCallOrder[0]!).toBeLessThan(
      windowMocks.isMinimized.mock.invocationCallOrder[0]!,
    );
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    expect(visibilityMocks.resume).not.toHaveBeenCalled();
    view.unmount();
  });

  it("waits for a pending pause before resuming after restore", async () => {
    let resolvePause!: () => void;
    visibilityMocks.pause.mockImplementation(
      () => new Promise<void>((resolve) => { resolvePause = resolve; }),
    );
    const view = render(<Harness />);
    await act(async () => {
      await flushMicrotasks();
    });

    windowMocks.minimized = true;
    await act(async () => {
      windowMocks.resize?.();
      await flushMicrotasks();
    });
    expect(visibilityMocks.pause).toHaveBeenCalledOnce();
    expect(visibilityMocks.resume).not.toHaveBeenCalled();

    windowMocks.minimized = false;
    await act(async () => {
      windowMocks.resize?.();
      await flushMicrotasks();
    });
    expect(visibilityMocks.resume).not.toHaveBeenCalled();

    await act(async () => {
      resolvePause();
      await flushMicrotasks();
    });
    expect(visibilityMocks.resume).toHaveBeenCalledOnce();
    expect(visibilityMocks.pause.mock.invocationCallOrder[0]!).toBeLessThan(
      visibilityMocks.resume.mock.invocationCallOrder[0]!,
    );
    view.unmount();
  });
});
