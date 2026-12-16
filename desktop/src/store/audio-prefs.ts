// F8-T07: ganho e atraso do áudio lembrados por aparelho (`localStorage`).
const KEY = "lc.audioPrefs";

export interface AudioPrefs {
  /** 0–2 (1 = 100%). */
  gain: number;
  /** 0–500, passo 5. */
  delayMs: number;
}

export const defaultAudioPrefs: AudioPrefs = { gain: 1, delayMs: 0 };

function readAll(storage: Storage): Record<string, unknown> {
  try {
    const value: unknown = JSON.parse(storage.getItem(KEY) ?? "{}");
    return typeof value === "object" && value !== null ? (value as Record<string, unknown>) : {};
  } catch {
    return {};
  }
}

export function sanitizeAudioPrefs(value: unknown): AudioPrefs {
  const source = (typeof value === "object" && value !== null ? value : {}) as Record<string, unknown>;
  const gain = typeof source.gain === "number" && source.gain >= 0 && source.gain <= 2
    ? Math.round(source.gain * 20) / 20
    : defaultAudioPrefs.gain;
  const delay = typeof source.delayMs === "number" && source.delayMs >= 0 && source.delayMs <= 500
    ? Math.round(source.delayMs / 5) * 5
    : defaultAudioPrefs.delayMs;
  return { gain, delayMs: delay };
}

export function loadAudioPrefs(deviceId: string, storage: Storage = localStorage): AudioPrefs {
  return sanitizeAudioPrefs(readAll(storage)[deviceId]);
}

export function saveAudioPrefs(
  deviceId: string,
  patch: Partial<AudioPrefs>,
  storage: Storage = localStorage,
): void {
  const all = readAll(storage);
  all[deviceId] = { ...sanitizeAudioPrefs(all[deviceId]), ...patch };
  storage.setItem(KEY, JSON.stringify(all));
}
