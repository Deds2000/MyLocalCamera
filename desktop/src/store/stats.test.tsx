import { act, render } from "@testing-library/react";
import { useStore } from "zustand";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createMockTauriAdapter, createTauriClient, type StatsEvent } from "@/lib/tauri";
import { useTauriEvents } from "@/hooks/useTauriEvents";
import { createAppStore, selectStats } from "./index";

describe("stats event → store slice (event propagation)", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("applies one injected event as one slice update with the supplied values", async () => {
    const adapter = createMockTauriAdapter();
    const client = createTauriClient(adapter);
    const store = createAppStore(client);
    let updates = 0;
    function StatsProbe() {
      useStore(store, selectStats);
      updates += 1;
      return null;
    }
    function Events() {
      useTauriEvents(client, store);
      return null;
    }
    const view = render(
      <>
        <Events />
        <StatsProbe />
      </>,
    );
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
    });
    const baseline = updates;
    const event: StatsEvent = {
      sessionId: "session-test",
      fps: 30,
      bitrateKbps: 900,
      rttMs: 12,
      lost: 0,
    };
    await act(async () => {
      adapter.emit("session://stats", event);
      await Promise.resolve();
    });
    expect(updates - baseline).toBe(1);
    expect(selectStats(store.getState())).toEqual(event);
    view.unmount();
  });
});
