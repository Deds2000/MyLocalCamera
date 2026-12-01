import type { StatsEvent } from "@/lib/tauri";
import type { AppSet } from "./types";

export interface StatsSlice {
  stats: StatsEvent | null;
  recentLostFrames: number;
  applyStatsEvent: (event: StatsEvent) => void;
  expireLostFrames: () => void;
}

export function createStatsSlice(set: AppSet): StatsSlice {
  const lossWindowMs = 10_000;
  let sessionId: string | undefined;
  let samples: { at: number; count: number }[] = [];

  function recentLoss(now: number): number {
    samples = samples.filter(({ at }) => now - at < lossWindowMs);
    return samples.reduce((total, { count }) => total + count, 0);
  }

  return {
    stats: null,
    recentLostFrames: 0,
    applyStatsEvent: (event) => {
      if (sessionId !== event.sessionId) samples = [];
      sessionId = event.sessionId;
      const now = Date.now();
      if (event.lost > 0) samples.push({ at: now, count: event.lost });
      set({ stats: { ...event }, recentLostFrames: recentLoss(now) });
    },
    expireLostFrames: () => {
      const recentLostFrames = recentLoss(Date.now());
      set((current) => current.recentLostFrames === recentLostFrames ? current : { recentLostFrames });
    },
  };
}
