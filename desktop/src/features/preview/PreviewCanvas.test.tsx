import { render, screen, waitFor } from "@testing-library/react";
import { createI18n } from "@localcamera/shared/i18n";
import { renderWithProviders } from "@localcamera/shared/test";
import { I18nextProvider } from "react-i18next";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PreviewCanvas } from "./PreviewCanvas";

const previewMocks = vi.hoisted(() => ({
  start: vi.fn(async () => undefined),
  pause: vi.fn(async () => undefined),
  resume: vi.fn(async () => undefined),
  stop: vi.fn(async () => undefined),
  setDrawingBlocked: vi.fn(),
  getMetrics: vi.fn(() => ({
    fps: 30,
    framesReceived: 30,
    framesDrawn: 30,
    framesDropped: 0,
    queuedFrames: 0,
    bytesReceived: 660_000,
    lastDrawTimestamp: 1,
  })),
  setActive: vi.fn(),
}));

vi.mock("@/lib/preview-player", () => ({
  createTauriPreviewTransport: vi.fn(() => ({})),
  PreviewPlayer: class {
    start = previewMocks.start;
    setDrawingBlocked = previewMocks.setDrawingBlocked;
    pause = previewMocks.pause;
    resume = previewMocks.resume;
    stop = previewMocks.stop;
    getMetrics = previewMocks.getMetrics;
  },
  setActivePreviewPlayer: previewMocks.setActive,
}));

describe("PreviewCanvas", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      value: "visible",
    });
  });

  it("pauses after startup when the document is already hidden and stops on cleanup", async () => {
    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      value: "hidden",
    });
    const { unmount } = await renderWithProviders(<PreviewCanvas />);
    expect(screen.getByRole("img", { name: "Prévia da câmera" })).toBeInTheDocument();
    await waitFor(() => expect(previewMocks.start).toHaveBeenCalledOnce());
    await waitFor(() => expect(previewMocks.pause).toHaveBeenCalledOnce());

    unmount();
    await waitFor(() => expect(previewMocks.stop).toHaveBeenCalledOnce());
    expect(previewMocks.resume).not.toHaveBeenCalled();
  });

  it("blocks drawing from initial reconnecting state without restarting the player", async () => {
    const i18n = await createI18n("pt-BR");
    const view = render(<PreviewCanvas reconnecting />, {
      wrapper: ({ children }) => <I18nextProvider i18n={i18n}>{children}</I18nextProvider>,
    });
    await waitFor(() => expect(previewMocks.start).toHaveBeenCalledOnce());
    expect(previewMocks.setDrawingBlocked).toHaveBeenCalledWith(true);

    view.rerender(<PreviewCanvas reconnecting={false} />);
    expect(previewMocks.setDrawingBlocked).toHaveBeenLastCalledWith(false);
    expect(previewMocks.start).toHaveBeenCalledOnce();
    expect(previewMocks.stop).not.toHaveBeenCalled();

    view.unmount();
    await waitFor(() => expect(previewMocks.stop).toHaveBeenCalledOnce());
  });

  it("reports stop failure without updating UI after unmount", async () => {
    const warning = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    previewMocks.stop.mockRejectedValueOnce(new Error("private transport detail"));
    const { unmount } = await renderWithProviders(<PreviewCanvas />);
    await waitFor(() => expect(previewMocks.start).toHaveBeenCalledOnce());

    unmount();
    await waitFor(() => expect(warning).toHaveBeenCalledWith("PREVIEW_STOP_FAILED"));
    warning.mockRestore();
  });
});
