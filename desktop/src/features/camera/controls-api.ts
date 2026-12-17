// F10-T10: comandos de controles de câmera sobre `send_camera_set`.
// Sliders: debounce de 100 ms por chave, o último valor sempre é enviado.
// `controls.focus.tap` é ação: vai pelo mesmo comando, mas nunca fica em `pending`.
import type { StoreApi } from "zustand/vanilla";
import { tauri, type TauriClient } from "@/lib/tauri";
import { appStore, type AppStore } from "@/store";
import type { SetItem, SetValue } from "@/store/camera-reconcile";
import { setCameraValues } from "./camera-api";

export const CONTROLS_DEBOUNCE_MS = 100;

const timers = new Map<string, number>();

/** Agenda o envio de `key`; um novo valor antes do prazo substitui o anterior. */
function sendDebounced(key: string, value: SetValue, store: StoreApi<AppStore>, delayMs: number): void {
  window.clearTimeout(timers.get(key));
  timers.set(key, window.setTimeout(() => {
    timers.delete(key);
    void setCameraValues([{ key, value }], store);
  }, delayMs));
}

/** Cancela envios agendados (troca de câmera/desconexão). */
export function cancelPendingControls(): void {
  for (const timer of timers.values()) window.clearTimeout(timer);
  timers.clear();
}

export function setZoom(value: number, store: StoreApi<AppStore> = appStore, delayMs = CONTROLS_DEBOUNCE_MS): void {
  sendDebounced("controls.zoom", value, store, delayMs);
}

export function setEv(value: number, store: StoreApi<AppStore> = appStore, delayMs = CONTROLS_DEBOUNCE_MS): void {
  sendDebounced("controls.ev", value, store, delayMs);
}

export function setAeLock(value: boolean, store: StoreApi<AppStore> = appStore): Promise<boolean> {
  return setCameraValues([{ key: "controls.aeLock", value }], store);
}

export function setFocusMode(mode: "auto" | "locked", store: StoreApi<AppStore> = appStore): Promise<boolean> {
  return setCameraValues([{ key: "controls.focus.mode", value: mode }], store);
}

/** Ponto 0..1 no quadro codificado. Ação: não marca `pending`. */
export async function tapFocus(
  x: number,
  y: number,
  store: StoreApi<AppStore> = appStore,
  client: TauriClient = tauri,
): Promise<boolean> {
  const clamp = (n: number) => Math.min(1, Math.max(0, n));
  const items: SetItem[] = [{ key: "controls.focus.tap", value: `${clamp(x).toFixed(4)},${clamp(y).toFixed(4)}` }];
  try {
    await client.invoke<void>("send_camera_set", { items });
    return true;
  } catch {
    store.getState().notifyCamera("settingNotSent");
    return false;
  }
}
