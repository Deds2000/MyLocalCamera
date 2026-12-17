import type {
  AdbDevicesSnapshot,
  AdbStatus,
  TauriClient,
  UsbDeviceInfo,
  UsbLifecycleEvent,
} from "@/lib/tauri";
import type { AppGet, AppSet } from "./types";

/** Aparelho USB visto pelo tracker (F5-T02); nunca traz o serial completo. */
export type UsbDevice = UsbDeviceInfo;

/** Estado de ciclo de vida mostrado na linha (F5-T05); `registered` não fica. */
export type UsbLifecycleState = "reconnecting" | "removed";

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
  /**
   * Ciclo de vida por serial curto (F5-T05, evento `usb-lifecycle`):
   * `reconnecting` (aparelho saiu/está offline) ou `removed` (não voltou no
   * prazo). Aparelho de volta como `device` sai daqui.
   */
  lifecycle: Record<string, UsbLifecycleState>;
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
  /** Aplica o evento `usb-lifecycle` (F5-T05). */
  applyUsbLifecycle: (event: UsbLifecycleEvent) => void;
  /** "Conectar" num aparelho `device`; erro fica na própria linha (F5-T04). */
  connectUsbDevice: (serialShort: string) => Promise<void>;
  /** F5-T11: liga/desliga a preferência no store e avisa o backend. */
  setUsbAutoConnectEnabled: (enabled: boolean) => Promise<void>;
  /**
   * Evento `usb-auto-connect` (F5-T11): o backend já filtrou (preferência
   * ligada, aparelho conhecido, transição, trava) e a UI decide aqui — sem
   * sessão ativa nem conexão em andamento, roda o fluxo `adb_connect`.
   */
  handleUsbAutoConnect: (serialShort: string) => Promise<void>;
}

/** Códigos aceitos de `adb_connect` (F5-T03/F5-T05); o resto vira `generic`. */
const CONNECT_ERROR_CODES = [
  "usb_window_failed",
  "reverse_failed",
  "reverse_port_busy",
  "am_start_failed",
  "adb_timeout",
  "device_not_found",
  "invalid_serial",
  "device_locked_or_asleep",
  "device_not_paired",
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
      lifecycle: {},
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
        // F5-T11: reenvia a preferência salva (padrão desligado) uma vez por store.
        await client.setUsbAutoConnect(get().settings.usbAutoConnect);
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
      set((state) => {
        // Aparelho de volta como `device` limpa o ciclo de vida pendente
        // (defensivo: o evento `registered` do backend já limpa).
        const back = new Set(
          devices.filter((device) => device.state === "device").map((device) => device.serialShort),
        );
        const lifecycle = Object.fromEntries(
          Object.entries(state.usb.lifecycle).filter(([serial]) => !back.has(serial)),
        );
        return { usb: { ...state.usb, devices, devicesLoaded: true, lifecycle } };
      });
    },
    applyUsbLifecycle: (event) => {
      set((state) => {
        const lifecycle = { ...state.usb.lifecycle };
        if (event.state === "registered") delete lifecycle[event.serialShort];
        else lifecycle[event.serialShort] = event.state;
        return { usb: { ...state.usb, lifecycle } };
      });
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
    setUsbAutoConnectEnabled: async (enabled) => {
      get().setUsbAutoConnectPreference(enabled);
      try {
        await client.setUsbAutoConnect(enabled);
      } catch {
        // Backend indisponível: a preferência fica salva e é reenviada na inicialização.
      }
    },
    handleUsbAutoConnect: async (serialShort) => {
      const state = get();
      const sessionActive =
        state.connection.state === "connected" ||
        state.connection.state === "connecting" ||
        state.connection.state === "pending";
      if (sessionActive || state.usb.connectingSerial !== null) return;
      await state.connectUsbDevice(serialShort);
    },
  };
}
