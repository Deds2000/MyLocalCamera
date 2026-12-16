// F8-T07: espelho do estado do áudio do PC (`audio_get_state` + evento `audio://state`).
import type { TauriClient } from "@/lib/tauri";
import type { AppGet, AppSet } from "./types";

export type AudioOutputState = "idle" | "playing" | "cable_missing" | "output_lost";

export interface AudioInfo {
  state: AudioOutputState;
  /** 0–2 (1 = 100%). */
  gain: number;
  delayMs: number;
  /** `null` = ainda não consultado. */
  cablePresent: boolean | null;
}

export interface AudioEvent {
  state: AudioOutputState;
  gain: number;
  delayMs: number;
}

export interface AudioSlice {
  audio: AudioInfo | null;
  loadAudio: () => Promise<void>;
  applyAudioEvent: (event: AudioEvent) => void;
  patchAudio: (patch: Partial<Pick<AudioInfo, "gain" | "delayMs">>) => void;
}

export function createAudioSlice(set: AppSet, get: AppGet, client: TauriClient): AudioSlice {
  return {
    audio: null,
    loadAudio: async () => {
      try {
        const info = await client.invoke<{
          state: AudioOutputState; gain: number; delayMs: number; cablePresent?: boolean | null;
        }>("audio_get_state");
        set({
          audio: {
            state: info.state,
            gain: info.gain,
            delayMs: info.delayMs,
            cablePresent: info.cablePresent ?? null,
          },
        });
      } catch {
        // Sem backend de áudio o rodapé continua "desligado"; nada a mostrar.
      }
    },
    applyAudioEvent: (event) => {
      const previous = get().audio;
      set({ audio: { ...event, cablePresent: previous?.cablePresent ?? null } });
    },
    patchAudio: (patch) => {
      const previous = get().audio;
      set({
        audio: { state: "idle", gain: 1, delayMs: 0, cablePresent: null, ...previous, ...patch },
      });
    },
  };
}
