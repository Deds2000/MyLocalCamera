import { useEffect } from "react";
import type { StoreApi } from "zustand/vanilla";
import type { AppStore } from "@/store";

/** Consulta o estado do áudio ao abrir a aba (reconfere o VB-CABLE depois de instalá-lo). */
export function useCableCheck(store: StoreApi<AppStore>): void {
  useEffect(() => {
    void store.getState().loadAudio();
  }, [store]);
}
