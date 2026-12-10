import { act, render, waitFor } from "@testing-library/react";
import { createElement } from "react";
import { describe, expect, it, vi } from "vitest";
import { createTauriClient, type HealthInfo, type StatsEvent, type TauriAdapter } from "@/lib/tauri";
import { createAppStore } from "@/store";
import { useTauriEvents } from "./useTauriEvents";

describe("useTauriEvents health subscription", () => {
  it("registers eight listeners, applies health and removes all on unmount", async () => {
    const callbacks = new Map<string, Set<(payload: unknown) => void>>();
    const calls: string[] = [];
    const adapter: TauriAdapter = {
      invoke: async <T,>(command: string): Promise<T> => {
        if (command === "get_health") return {
          server: { state: "listening", port: 48650, effectivePort: 48650 },
          stubs: [],
        } as T;
        if (command === "list_trusted") return [] as T;
        if (command === "get_connection_info") throw new Error("unused");
        return undefined as T;
      },
      listen: async <T,>(event: string, handler: (payload: T) => void) => {
        calls.push(event);
        const handlers = callbacks.get(event) ?? new Set();
        handlers.add(handler as (payload: unknown) => void);
        callbacks.set(event, handlers);
        return () => handlers.delete(handler as (payload: unknown) => void);
      },
    };
    const store = createAppStore(createTauriClient(adapter));
    function Events() {
      useTauriEvents(createTauriClient(adapter), store);
      return null;
    }
    let unmount: (() => void) | undefined;
    try {
      unmount = render(createElement(Events)).unmount;
      await waitFor(() => {
        expect(calls).toHaveLength(8);
        expect(callbacks.size).toBe(8);
        expect([...callbacks.values()].every((handlers) => handlers.size === 1)).toBe(true);
      });
      expect(calls[0]).toBe("health://changed");
      expect(calls).toContain("usb-auto-connect");
      const changed: HealthInfo = {
        server: { state: "failed", port: 48650, effectivePort: 0 },
        discovery: { state: "unavailable", reason: "server_down" },
        stubs: [],
      };
      act(() => {
        for (const handler of callbacks.get("health://changed") ?? []) handler(changed);
      });
      expect(store.getState().health.data).toEqual(changed);
      unmount();
      unmount = undefined;
      expect([...callbacks.values()].every((handlers) => handlers.size === 0)).toBe(true);
    } finally {
      unmount?.();
    }
  });
});

describe("useTauriEvents stats instrumentation", () => {
  it("preserves every payload in a deterministic simulated 2Hz sample", async () => {
    const callbacks = new Map<string, Set<(payload: unknown) => void>>();
    const adapter: TauriAdapter = {
      invoke: async <T,>(command: string): Promise<T> => {
        if (command === "get_health") return {
          server: { state: "listening", port: 48650, effectivePort: 48650 },
          stubs: [],
        } as T;
        if (command === "list_trusted") return [] as T;
        if (command === "get_connection_info") throw new Error("unused");
        return undefined as T;
      },
      listen: async <T,>(event: string, handler: (payload: T) => void) => {
        const handlers = callbacks.get(event) ?? new Set();
        handlers.add(handler as (payload: unknown) => void);
        callbacks.set(event, handlers);
        return () => handlers.delete(handler as (payload: unknown) => void);
      },
    };
    const store = createAppStore(createTauriClient(adapter));
    const priorDescriptor = Object.getOwnPropertyDescriptor(window, "__F3T10StatsEvent");
    const times = Array.from({ length: 10 }, (_, index) => index * 500);
    const sampleDurationMs = 5000;
    let nextTime = 0;
    let now: { mockRestore: () => void } | undefined;
    const sink = vi.fn<(timestamp: number) => void>();
    const applied: Array<StatsEvent | null> = [];
    const unsubscribe = store.subscribe((state, previous) => {
      if (state.stats !== previous.stats) applied.push(state.stats);
    });
    let view: ReturnType<typeof render> | undefined;
    try {
      Object.defineProperty(window, "__F3T10StatsEvent", { configurable: true, value: sink });
      function Events() {
        useTauriEvents(createTauriClient(adapter), store);
        return null;
      }
      view = render(createElement(Events));
      await waitFor(() => {
        expect(callbacks.size).toBe(8);
        expect([...callbacks.values()].every((handlers) => handlers.size === 1)).toBe(true);
      });
      now = vi.spyOn(performance, "now").mockImplementation(() => times[nextTime++]!);
      const payloads: StatsEvent[] = times.map((_, index) => ({
        sessionId: "stats-session",
        fps: 30 + index,
        bitrateKbps: 900 + index,
        rttMs: 12 + index,
        lost: index,
      }));
      act(() => {
        for (const payload of payloads) {
          for (const handler of callbacks.get("session://stats") ?? []) handler(payload);
        }
      });
      expect(sink.mock.calls.map(([timestamp]) => timestamp)).toEqual(times);
      expect(applied).toEqual(payloads);
      expect(store.getState().stats).toEqual(payloads.at(-1));
      const timestamps = sink.mock.calls.map(([timestamp]) => timestamp);
      expect(timestamps.slice(1).map((timestamp, index) => timestamp - timestamps[index]!))
        .toEqual(Array(9).fill(500));
      expect(timestamps.length * 1000 / sampleDurationMs).toBeLessThanOrEqual(2);
      view.unmount();
      view = undefined;
      expect([...callbacks.values()].every((handlers) => handlers.size === 0)).toBe(true);
    } finally {
      try {
        unsubscribe();
      } finally {
        try {
          view?.unmount();
        } finally {
          try {
            if (priorDescriptor) Object.defineProperty(window, "__F3T10StatsEvent", priorDescriptor);
            else delete (window as Window & { __F3T10StatsEvent?: (timestampMs: number) => void }).__F3T10StatsEvent;
          } finally {
            now?.mockRestore();
          }
        }
      }
    }
  });

  it("isolates the development stats sink from applying stats", async () => {
    const callbacks = new Map<string, Set<(payload: unknown) => void>>();
    const adapter: TauriAdapter = {
      invoke: async <T,>(command: string): Promise<T> => {
        if (command === "get_health") return {
          server: { state: "listening", port: 48650, effectivePort: 48650 },
          stubs: [],
        } as T;
        if (command === "list_trusted") return [] as T;
        if (command === "get_connection_info") throw new Error("unused");
        return undefined as T;
      },
      listen: async <T,>(event: string, handler: (payload: T) => void) => {
        const handlers = callbacks.get(event) ?? new Set();
        handlers.add(handler as (payload: unknown) => void);
        callbacks.set(event, handlers);
        return () => handlers.delete(handler as (payload: unknown) => void);
      },
    };
    const store = createAppStore(createTauriClient(adapter));
    const priorDescriptor = Object.getOwnPropertyDescriptor(window, "__F3T10StatsEvent");
    const sink = vi.fn((timestamp: number) => {
      expect(Number.isFinite(timestamp)).toBe(true);
      throw new Error("instrumentation failure");
    });
    let view: ReturnType<typeof render> | undefined;
    try {
      Object.defineProperty(window, "__F3T10StatsEvent", {
        configurable: true,
        value: sink,
      });
      function Events() {
        useTauriEvents(createTauriClient(adapter), store);
        return null;
      }
      view = render(createElement(Events));
      await waitFor(() => {
        expect(callbacks.size).toBe(8);
        expect([...callbacks.values()].every((handlers) => handlers.size === 1)).toBe(true);
      });
      const payload: StatsEvent = {
        sessionId: "stats-session",
        fps: 30,
        bitrateKbps: 900,
        rttMs: 12,
        lost: 0,
      };
      act(() => {
        for (const handler of callbacks.get("session://stats") ?? []) handler(payload);
      });
      expect(sink).toHaveBeenCalledOnce();
      expect(sink).toHaveBeenCalledWith(expect.any(Number));
      const [timestamp] = sink.mock.calls[0] ?? [];
      expect(Number.isFinite(timestamp)).toBe(true);
      expect(sink.mock.calls[0]).toHaveLength(1);
      expect(store.getState().stats).toEqual(payload);
      view.unmount();
      view = undefined;
      expect([...callbacks.values()].every((handlers) => handlers.size === 0)).toBe(true);
    } finally {
      view?.unmount();
      if (priorDescriptor) Object.defineProperty(window, "__F3T10StatsEvent", priorDescriptor);
      else delete (window as Window & { __F3T10StatsEvent?: (timestampMs: number) => void }).__F3T10StatsEvent;
    }
  });
});
