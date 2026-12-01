import { act, render, screen } from "@testing-library/react";
import { Profiler, StrictMode } from "react";
import { useStore } from "zustand";
import { describe, expect, it } from "vitest";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import {
  createCanvas,
  imageBitmapFromBlob,
  mockTransport,
} from "@/lib/preview-player.test-helpers";
import { PreviewPlayer } from "@/lib/preview-player";
import {
  createMockTauriAdapter,
  createTauriClient,
  type EventHandler,
  type StatsEvent,
} from "@/lib/tauri";
import { createAppStore, selectStats } from "@/store";

/**
 * Unit characterization only; not approval of AT-3.08/PT-3.05.
 *
 * Frames and stats are mock injections. The timed schedule verifies the
 * event→slice path against its expected 2 Hz input; backend cadence is covered
 * separately by the server test and AT-3.08 runtime evidence.
 * Runtime/temporal AT-3.08 and PT-3.05 remain separate criteria.
 */

const FRAMES = 150;
const STATS_EVENTS = 10;

function waitForDrawn(drawn: number[], marker: number): Promise<void> {
  const deadline = Date.now() + 2000;
  return new Promise((resolve, reject) => {
    const check = () => {
      if (drawn.includes(marker)) {
        resolve();
      } else if (Date.now() > deadline) {
        reject(new Error(`frame ${marker} was not drawn`));
      } else {
        setTimeout(check, 1);
      }
    };
    check();
  });
}

describe("UI performance rules (F3-T10, unit)", () => {
  it("draws frames without React renders and applies complete 2 Hz stats events", async () => {
    const adapter = createMockTauriAdapter();
    const client = createTauriClient(adapter);
    const store = createAppStore(client);
    const renderPhases: string[] = [];
    const statsArrivals: number[] = [];
    const originalListen = adapter.listen.bind(adapter);
    let resolveStatsListener!: () => void;
    const statsListenerReady = new Promise<void>((resolve) => {
      resolveStatsListener = resolve;
    });
    let activeStatsListeners = 0;
    adapter.listen = async <T,>(event: string, handler: EventHandler<T>) => {
      const unlisten = await originalListen(event, handler);
      if (event !== "session://stats") return unlisten;
      activeStatsListeners += 1;
      setTimeout(() => {
        if (activeStatsListeners > 0) resolveStatsListener();
      }, 0);
      let listening = true;
      return () => {
        if (!listening) return;
        listening = false;
        activeStatsListeners -= 1;
        unlisten();
      };
    };
    const unsubscribeStats = store.subscribe((state, previous) => {
      if (state.stats !== previous.stats) statsArrivals.push(performance.now());
    });

    function StatsChip() {
      const stats = useStore(store, selectStats);
      return <span data-testid="stats-chip">{stats ? String(stats.fps) : "0"}</span>;
    }

    function Shell() {
      useTauriEvents(client, store);
      return (
        <div data-testid="shell">
          <div data-testid="preview-root" />
          <StatsChip />
        </div>
      );
    }

    const view = render(
      <StrictMode>
        <Profiler id="shell" onRender={(_id, phase) => renderPhases.push(phase)}>
          <Shell />
        </Profiler>
      </StrictMode>,
    );

    let player: PreviewPlayer | null = null;
    let playerMayNeedStop = false;
    try {
      await act(async () => {
        let timeout: ReturnType<typeof setTimeout> | undefined;
        try {
          await Promise.race([
            statsListenerReady,
            new Promise<never>((_resolve, reject) => {
              timeout = setTimeout(
                () => reject(new Error("session://stats listener registration timed out")),
                2_000,
              );
            }),
          ]);
        } finally {
          if (timeout !== undefined) clearTimeout(timeout);
        }
      });

      // The canvas lives outside the React render cycle (imperative draw, F3-T09).
      const { canvas, drawn } = createCanvas();
      screen.getByTestId("preview-root").appendChild(canvas);
      const { transport, send } = mockTransport();
      const activePlayer = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);
      player = activePlayer;
      playerMayNeedStop = true;

      await act(async () => {
        await activePlayer.start();
      });

      const baseline = renderPhases.length;

      // 150 frames: zero React renders (no setState per frame).
      for (let frame = 1; frame <= FRAMES; frame += 1) {
        send(frame);
        await waitForDrawn(drawn, frame);
      }
      expect(drawn).toHaveLength(FRAMES);
      expect(activePlayer.getMetrics().framesDrawn).toBe(FRAMES);
      expect(renderPhases).toHaveLength(baseline);

      // Ten complete mock payloads, one per 500 ms; count actual slice updates.
      for (let event = 1; event <= STATS_EVENTS; event += 1) {
        const payload: StatsEvent = {
          sessionId: "perf-session",
          fps: 30,
          bitrateKbps: 900,
          rttMs: 12,
          lost: 0,
        };
        await act(async () => {
          adapter.emit("session://stats", payload);
        });
        expect(selectStats(store.getState())).toEqual(payload);
        if (event < STATS_EVENTS) {
          await new Promise((resolve) => setTimeout(resolve, 500));
        }
      }
      expect(screen.getByTestId("stats-chip").textContent).toBe("30");
      expect(renderPhases.length - baseline).toBe(STATS_EVENTS);
      expect(statsArrivals).toHaveLength(STATS_EVENTS);
      for (const end of statsArrivals) {
        const inWindow = statsArrivals.filter(
          (arrival) => arrival >= end - 500 && arrival <= end,
        ).length;
        expect(inWindow).toBeLessThanOrEqual(2);
      }
    } finally {
      unsubscribeStats();
      try {
        if (playerMayNeedStop && player !== null) {
          const activePlayer = player;
          await act(async () => {
            await activePlayer.stop();
          });
        }
      } finally {
        view.unmount();
      }
    }

  }, 15_000);
});
