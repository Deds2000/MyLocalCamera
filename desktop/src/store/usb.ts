import type { AdbDevicesSnapshot, AdbStatus, TauriClient, UsbDeviceInfo } from "@/lib/tauri";
import type { AppGet, AppSet } from "./types";

/** Aparelho USB visto pelo tracker (F5-T02); nunca traz o serial completo. */
export type UsbDevice = UsbDeviceInfo;

export interface UsbConnectError {
  serialShort: string;
  /** Código de erro de `adb_connect` (F5-T03); desconhecido vira `generic`. */
  code: string;
}

export interface UsbSnapshot {
  devices: UsbDevice[];
  /** true após a primeira leitura de `adb_devices` (comando ou evento). */
  devicesLoaded: boolean;
  /** Estado transitório "conectando" enquanto `adb_connect` roda. */
  connectingSerial: string | null;
  connectError: UsbConnectError | null;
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
  /** Snapshot inicial da lista de aparelhos USB (comando `adb_devices`). */
  loadUsbDevices: () => Promise<void>;
  /** Aplica o evento `adb-devices` (emitido só quando o snapshot muda). */
  applyUsbDevices: (devices: UsbDevice[]) => void;
  /** "Conectar" num aparelho `device`; erro fica na própria linha (F5-T04). */
  connectUsbDevice: (serialShort: string) => Promise<void>;
}

/** Códigos aceitos de `adb_connect` (F5-T03); o resto vira `generic`. */
const CONNECT_ERROR_CODES = [
  "usb_window_failed",
  "reverse_failed",
  "reverse_port_busy",
  "am_start_failed",
  "adb_timeout",
  "device_not_found",
  "invalid_serial",
] as const;

function connectErrorCode(error: unknown): string {
  const text =
    typeof error === "string" ? error : String((error as Error | undefined)?.message ?? error ?? "");
  return CONNECT_ERROR_CODES.find((code) => text.includes(code)) ?? "generic";
}

export function createUsbSlice(set: AppSet, get: AppGet, client: TauriClient): UsbSlice {
  let initialized = false;
  return {
    usb: {
      devices: [],
      devicesLoaded: false,
      connectingSerial: null,
      connectError: null,
      adbStatus: null,
      adbLoading: false,
    },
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
    loadUsbDevices: async () => {
      try {
        const snapshot: AdbDevicesSnapshot = await client.getAdbDevices();
        set((state) => ({ usb: { ...state.usb, devices: snapshot.devices, devicesLoaded: true } }));
      } catch {
        // Backend indisponível: lista segue vazia, sem inventar aparelho.
        set((state) => ({ usb: { ...state.usb, devicesLoaded: true } }));
      }
    },
    applyUsbDevices: (devices) => {
      set((state) => ({ usb: { ...state.usb, devices, devicesLoaded: true } }));
    },
    connectUsbDevice: async (serialShort) => {
      set((state) => ({ usb: { ...state.usb, connectingSerial: serialShort, connectError: null } }));
      try {
        await client.adbConnect(serialShort);
      } catch (error) {
        set((state) => ({
          usb: { ...state.usb, connectError: { serialShort, code: connectErrorCode(error) } },
        }));
      } finally {
        set((state) => ({ usb: { ...state.usb, connectingSerial: null } }));
      }
    },
  };
}
