import type { AdbStatus, TauriClient } from "@/lib/tauri";
import type { AppGet, AppSet } from "./types";

export interface UsbDevice {
  id: string;
  state: string;
}

export interface UsbSnapshot {
  devices: UsbDevice[];
  /** Estado do ADB lido do backend (F5-T01); `null` até a primeira leitura. */
  adbStatus: AdbStatus | null;
  adbLoading: boolean;
}

export interface UsbSlice {
  usb: UsbSnapshot;
  loadAdbStatus: () => Promise<void>;
  applyAdbPath: (path: string | null) => Promise<AdbStatus>;
  /** Reenvia o `adbPath` salvo em localStorage ao backend uma única vez. */
  initializeAdb: () => Promise<void>;
}

/** A lista de aparelhos USB chega com o tracker (F5-T02); aqui só o ADB. */
export function createUsbSlice(set: AppSet, get: AppGet, client: TauriClient): UsbSlice {
  let initialized = false;
  return {
    usb: { devices: [], adbStatus: null, adbLoading: false },
    loadAdbStatus: async () => {
      set((state) => ({ usb: { ...state.usb, adbLoading: true } }));
      try {
        const status = await client.getAdbStatus();
        set((state) => ({ usb: { ...state.usb, adbStatus: status } }));
      } finally {
        set((state) => ({ usb: { ...state.usb, adbLoading: false } }));
      }
    },
    applyAdbPath: async (path) => {
      get().setAdbPathPreference(path);
      const status = await client.setAdbPath(path);
      set((state) => ({ usb: { ...state.usb, adbStatus: status } }));
      return status;
    },
    initializeAdb: async () => {
      if (initialized) return;
      initialized = true;
      try {
        await get().applyAdbPath(get().settings.adbPath);
      } catch {
        // Backend indisponível: a UI segue sem estado de ADB, sem inventar nada.
      }
    },
  };
}