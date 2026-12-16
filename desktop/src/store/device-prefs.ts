// F6-T10: espelho, rotação e ajuste da saída lembrados por aparelho.
import { getPath, type CameraStateEvent, type SetItem } from "./camera-reconcile";

const KEY = "lc.devicePrefs";
const VERSION = 1;

export interface DevicePrefs {
  mirror: { back: boolean; front: boolean };
  rotation: { back: number; front: number };
  fit: "contain" | "cover";
}

export const defaultPrefs: DevicePrefs = {
  mirror: { back: false, front: false },
  rotation: { back: 0, front: 0 },
  fit: "contain",
};

type Stored = { schemaVersion: number; devices: Record<string, unknown> };

/** `null` = gravado por uma versão futura: não ler e não sobrescrever. */
function readAll(storage: Storage): Stored | null {
  const raw = storage.getItem(KEY);
  if (raw === null) return { schemaVersion: VERSION, devices: {} };
  try {
    const value = JSON.parse(raw) as Partial<Stored> | null;
    if (typeof value !== "object" || value === null) return { schemaVersion: VERSION, devices: {} };
    if (typeof value.schemaVersion === "number" && value.schemaVersion > VERSION) return null;
    const devices = typeof value.devices === "object" && value.devices !== null ? value.devices : {};
    return { schemaVersion: VERSION, devices };
  } catch {
    return { schemaVersion: VERSION, devices: {} };
  }
}

const isRotation = (value: unknown): value is number =>
  value === 0 || value === 90 || value === 180 || value === 270;

export function sanitize(value: unknown): DevicePrefs {
  const bool = (path: string) => getPath(value, path) === true;
  const rot = (path: string) => {
    const x = getPath(value, path);
    return isRotation(x) ? x : 0;
  };
  return {
    mirror: { back: bool("mirror.back"), front: bool("mirror.front") },
    rotation: { back: rot("rotation.back"), front: rot("rotation.front") },
    fit: getPath(value, "fit") === "cover" ? "cover" : "contain",
  };
}

export function loadPrefs(deviceId: string, storage: Storage = localStorage): DevicePrefs | null {
  const entry = readAll(storage)?.devices[deviceId];
  return entry === undefined ? null : sanitize(entry);
}

export function savePrefs(deviceId: string, prefs: DevicePrefs, storage: Storage = localStorage): void {
  const all = readAll(storage);
  if (all === null) return;
  all.devices[deviceId] = prefs;
  storage.setItem(KEY, JSON.stringify(all));
}

/** Itens de SET necessários para o celular ficar igual ao salvo. */
export function restoreItems(state: CameraStateEvent, prefs: DevicePrefs): SetItem[] {
  const items: SetItem[] = [];
  for (const face of ["back", "front"] as const) {
    if (state.presentation.mirror[face] !== prefs.mirror[face]) {
      items.push({ key: `presentation.mirror.${face}`, value: prefs.mirror[face] });
    }
    if (state.presentation.rotation[face] !== prefs.rotation[face]) {
      items.push({ key: `presentation.rotation.${face}`, value: prefs.rotation[face] });
    }
  }
  return items;
}
