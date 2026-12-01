import { act, render, screen } from "@testing-library/react";
import { I18nextProvider } from "react-i18next";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { createI18n } from "@localcamera/shared/i18n";
import { createAppStore } from "@/store";
import { PreviewOverlays } from "./PreviewOverlays";

describe("PreviewOverlays", () => {
  let store: ReturnType<typeof createAppStore>;
  let i18n: Awaited<ReturnType<typeof createI18n>>;

  beforeEach(async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-01T00:00:00Z"));
    store = createAppStore();
    i18n = await createI18n("en");
  });

  afterEach(() => vi.useRealTimers());

  const mount = (reconnecting = false) => render(
    <I18nextProvider i18n={i18n}>
      <div className="relative">
        <PreviewOverlays store={store} height={1080} reconnecting={reconnecting} />
      </div>
    </I18nextProvider>,
  );

  const updateStats = (rttMs: number | null, lost = 0, fps = 30) => {
    act(() => store.getState().applyStatsEvent({
      sessionId: "session",
      fps,
      bitrateKbps: 8_000,
      rttMs,
      lost,
    }));
  };

  it("formats resolution and bitrate and applies RTT severity thresholds", () => {
    mount();
    updateStats(80);
    expect(screen.getByTestId("preview-resolution-chip")).toHaveTextContent("1080p · 30");
    expect(screen.getByTestId("preview-bitrate-chip")).toHaveTextContent("8.0 Mbps");
    expect(screen.getByTestId("preview-latency-chip")).toHaveAttribute("data-severity", "normal");

    updateStats(81);
    expect(screen.getByTestId("preview-latency-chip")).toHaveAttribute("data-severity", "warn");
    updateStats(200);
    expect(screen.getByTestId("preview-latency-chip")).toHaveAttribute("data-severity", "warn");
    updateStats(201);
    expect(screen.getByTestId("preview-latency-chip")).toHaveAttribute("data-severity", "danger");
  });

  it("shows only drops within the rolling ten-second window", () => {
    mount(true);
    updateStats(20, 2);
    expect(screen.getByTestId("preview-dropped-chip")).toHaveTextContent("2 dropped");

    act(() => vi.advanceTimersByTime(5_000));
    updateStats(20, 1);
    expect(screen.getByTestId("preview-dropped-chip")).toHaveTextContent("3 dropped");

    act(() => vi.advanceTimersByTime(5_000));
    expect(screen.getByTestId("preview-dropped-chip")).toHaveTextContent("1 dropped");

    act(() => vi.advanceTimersByTime(5_000));
    expect(screen.queryByTestId("preview-dropped-chip")).not.toBeInTheDocument();
  });

  it("marks reconnecting status as warn", () => {
    mount(true);
    updateStats(90);
    expect(screen.getByTestId("preview-live-chip")).toHaveTextContent("Reconnecting…");
    expect(screen.getByTestId("preview-live-chip")).toHaveClass("text-warn");
  });
});
