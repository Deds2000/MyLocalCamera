// F6-T10: restaura espelho/rotação/ajuste do aparelho ao conectar e grava as mudanças.
// Ordem por sessão: primeiro restaura; só depois que o STATE confirma é que passa a salvar
// (o celular começa com espelho desligado e rotação 0 e sobrescreveria o que está salvo).
import { useEffect } from "react";
import type { StoreApi } from "zustand/vanilla";
import { tauri } from "@/lib/tauri";
import { appStore, type AppStore } from "@/store";
import { defaultPrefs, loadPrefs, restoreItems, savePrefs } from "@/store/device-prefs";
import { setCameraValues } from "./camera-api";

export function useDevicePrefs(store: StoreApi<AppStore> = appStore): void {
  useEffect(() => {
    type Phase = "waiting" | "restoring" | "saving";
    let phase: Phase = "waiting";

    return store.subscribe((state, previous) => {
      if (state.cameraState === null) {
        phase = "waiting";
        return;
      }
      if (state.cameraState === previous.cameraState) return;
      const deviceId = state.connection.device?.deviceId;
      if (!deviceId) return;

      const saved = loadPrefs(deviceId);
      if (phase === "waiting") {
        void tauri.invoke("set_output_fit", { fit: saved?.fit ?? "contain" }).catch(() => {});
        const items = saved ? restoreItems(state.cameraState, saved) : [];
        if (items.length === 0) {
          phase = "saving";
          return;
        }
        phase = "restoring";
        void setCameraValues(items, store).then((sent) => {
          if (!sent) phase = "waiting";
        });
        return;
      }
      if (phase === "restoring") {
        if (saved && restoreItems(state.cameraState, saved).length === 0) phase = "saving";
        return;
      }
      savePrefs(deviceId, {
        fit: saved?.fit ?? defaultPrefs.fit,
        mirror: { ...state.cameraState.presentation.mirror },
        rotation: { ...state.cameraState.presentation.rotation },
      });
    });
  }, [store]);
}
