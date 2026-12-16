import type { StatsEvent } from "@/lib/tauri";
import type { AppSet } from "./types";

export interface StatsSlice {
  stats: StatsEvent | null;
  recentLostFrames: number;
  /** F6-T09: últimas 60 medições de bitrate, para o diagnóstico. */
  bitrateHistoryKbps: number[];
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
    bitrateHistoryKbps: [],
    applyStatsEvent: (event) => {
      if (sessionId !== event.sessionId) samples = [];
      sessionId = event.sessionId;
      const now = Date.now();
      if (event.lost > 0) samples.push({ at: now, count: event.lost });
      set((current) => ({
        stats: { ...event },
        recentLostFrames: recentLoss(now),
        bitrateHistoryKbps: [...current.bitrateHistoryKbps, Math.round(event.bitrateKbps)].slice(-60),
      }));
    },
    expireLostFrames: () => {
      const recentLostFrames = recentLoss(Date.now());
      set((current) => current.recentLostFrames === recentLostFrames ? current : { recentLostFrames });
    },
  };
}
