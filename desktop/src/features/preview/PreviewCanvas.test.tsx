import { screen, waitFor } from "@testing-library/react";
import { renderWithProviders } from "@localcamera/shared/test";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { PreviewCanvas } from "./PreviewCanvas";

const previewMocks = vi.hoisted(() => ({
  start: vi.fn(async () => undefined),
  pause: vi.fn(async () => undefined),
  resume: vi.fn(async () => undefined),
  stop: vi.fn(async () => undefined),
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
