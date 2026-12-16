// F8-T07: ao chegar o primeiro STATE de uma sessão, reaplica ganho e atraso salvos do aparelho
// (padrão 100% e 0 ms, para o valor de outro aparelho não vazar).
import { useEffect } from "react";
import type { StoreApi } from "zustand/vanilla";
import { tauri } from "@/lib/tauri";
import { appStore, type AppStore } from "@/store";
import { loadAudioPrefs } from "@/store/audio-prefs";

export function useAudioPrefs(store: StoreApi<AppStore> = appStore): void {
  useEffect(() => {
    return store.subscribe((state, previous) => {
      if (state.cameraState === null || previous.cameraState !== null) return;
      const deviceId = state.connection.device?.deviceId;
      if (!deviceId) return;
      const prefs = loadAudioPrefs(deviceId);
      void tauri.invoke("audio_set_gain", { gain: prefs.gain }).catch(() => {});
      void tauri.invoke("audio_set_delay", { ms: prefs.delayMs }).catch(() => {});
      state.patchAudio(prefs);
    });
  }, [store]);
}
