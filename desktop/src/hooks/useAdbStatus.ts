import { useEffect } from "react";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { appStore, type AppStore, type UsbSnapshot } from "@/store";

/**
 * Estado do ADB para a UI (F5-T01) e garantia de inicialização: o caminho
 * salvo em localStorage é reenviado ao backend uma única vez por store.
 */
export function useAdbStatus(store: StoreApi<AppStore> = appStore): UsbSnapshot {
  const usb = useStore(store, (state) => state.usb);
  useEffect(() => {
    void store.getState().initializeAdb();
  }, [store]);
  return usb;
}