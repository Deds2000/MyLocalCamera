// F6-T03: funções puras de reconciliação do STATE (OTimista/rev/pending).
// Sem React e sem i18n: testável isoladamente (UT-6.06/UT-6.07/FT-6.03).
export type SetValue = string | number | boolean;
export interface SetItem { key: string; value: SetValue }
export interface Rejected { key: string; reason: string }

/** `STATE.controls` (protocolo 1.2) da câmera ativa; ausente em celular 1.0/1.1. */
export interface ControlsState {
  zoom: number;
  lens: string;
  ev: number;
  aeLock: boolean;
  focus: { mode: "auto" | "tap" | "locked"; x?: number; y?: number };
}

export interface CameraStateEvent {
  rev: number;
  camera: { mode: string; active: string };
  video: { width: number; height: number; fps: number; bitrateKbps: number; bitrateAuto?: boolean };
  presentation: {
    mirror: { back: boolean; front: boolean };
    rotation: { back: number; front: number };
  };
  audio: { enabled: boolean; gain: number };
  /** Controles da câmera ativa (1.2); indefinido = celular antigo. */
  controls?: ControlsState;
  /** Omitido pelo Rust quando vazio. */
  rejected?: Rejected[];
}

export type Pending = Record<string, { value: SetValue; sentAt: number }>;

export interface ReconcileState {
  cameraState: CameraStateEvent | null;
  lastRev: number;
  pending: Pending;
}

export const PENDING_TIMEOUT_MS = 2_000;

export function getPath(source: unknown, key: string): unknown {
  return key.split(".").reduce<unknown>((node, part) => {
    if (typeof node !== "object" || node === null) return undefined;
    return (node as Record<string, unknown>)[part];
  }, source);
}

export function reduceState(
  current: ReconcileState,
  event: CameraStateEvent,
): { next: ReconcileState; rejected: Rejected[] } {
  const rejected = event.rejected ?? [];
  if (event.rev < current.lastRev) return { next: current, rejected: [] };
  if (event.rev === current.lastRev && rejected.length === 0) return { next: current, rejected: [] };

  const refused = new Set(rejected.map((item) => item.key));
  const pending: Pending = {};
  for (const [key, entry] of Object.entries(current.pending)) {
    if (refused.has(key)) continue;
    if (getPath(event, key) === entry.value) continue;
    pending[key] = entry;
  }
  return { next: { cameraState: event, lastRev: event.rev, pending }, rejected };
}

export function addPending(pending: Pending, items: SetItem[], now: number): Pending {
  const next = { ...pending };
  for (const item of items) next[item.key] = { value: item.value, sentAt: now };
  return next;
}

export function expire(pending: Pending, now: number): Pending {
  const kept = Object.entries(pending).filter(([, entry]) => now - entry.sentAt <= PENDING_TIMEOUT_MS);
  return kept.length === Object.keys(pending).length ? pending : Object.fromEntries(kept);
}
