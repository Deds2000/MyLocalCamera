// F8-T07: ações do áudio na UI. Ligar/desligar vai por `SET audio.enabled` (reconcilia pelo STATE);
// ganho e atraso são do PC (`audio_set_gain` também avisa o celular por `SET audio.gain`).
import type { StoreApi } from "zustand/vanilla";
import { tauri, type TauriClient } from "@/lib/tauri";
import { appStore, type AppStore } from "@/store";
import { getPath } from "@/store/camera-reconcile";
import { saveAudioPrefs } from "@/store/audio-prefs";
import { setCameraValues } from "@/features/camera/camera-api";

type AudioView = Pick<AppStore, "cameraState" | "cameraPending">;

/** Valor mostrado: pendente primeiro, senão o `audio.enabled` do STATE; sem sessão = desligado. */
export function selectAudioEnabled(view: AudioView): boolean {
  const entry = view.cameraPending["audio.enabled"];
  if (entry) return entry.value === true;
  return getPath(view.cameraState, "audio.enabled") === true;
}

export function setAudioEnabled(enabled: boolean, store: StoreApi<AppStore> = appStore): Promise<boolean> {
  return setCameraValues([{ key: "audio.enabled", value: enabled }], store);
}

export function toggleAudio(store: StoreApi<AppStore> = appStore): Promise<boolean> {
  return setAudioEnabled(!selectAudioEnabled(store.getState()), store);
}

function currentDeviceId(store: StoreApi<AppStore>): string | undefined {
  return store.getState().connection.device?.deviceId;
}

export async function setAudioGain(
  gain: number,
  store: StoreApi<AppStore> = appStore,
  client: TauriClient = tauri,
): Promise<void> {
  await client.invoke<void>("audio_set_gain", { gain });
  store.getState().patchAudio({ gain });
  const deviceId = currentDeviceId(store);
  if (deviceId) saveAudioPrefs(deviceId, { gain });
}

export async function setAudioDelay(
  delayMs: number,
  store: StoreApi<AppStore> = appStore,
  client: TauriClient = tauri,
): Promise<void> {
  await client.invoke<void>("audio_set_delay", { ms: delayMs });
  store.getState().patchAudio({ delayMs });
  const deviceId = currentDeviceId(store);
  if (deviceId) saveAudioPrefs(deviceId, { delayMs });
}
