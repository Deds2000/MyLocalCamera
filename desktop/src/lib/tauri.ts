import { invoke as tauriInvoke } from "@tauri-apps/api/core";
import { listen as tauriListen, type UnlistenFn } from "@tauri-apps/api/event";

export interface NetworkInterface {
  name: string;
  ip: string;
  isVirtual: boolean;
}

export interface ConnectionInfo {
  port: number;
  effectivePort: number;
  interfaces: NetworkInterface[];
  qrcodeUri: string;
  pairCodeMasked: string;
  pcId: string;
  name: string;
}

export interface TrustedDevice {
  deviceId: string;
  name: string;
  model: string | null;
  lastSeen: number;
  lastIp: string;
}

export interface HealthInfo {
  server: {
    state: "listening" | "altPort" | "failed";
    port: number;
    effectivePort: number;
  };
  /** F5-T06: disponibilidade do anúncio mDNS para o indicador Descoberta. */
  discovery: {
    state: "active" | "unavailable";
    reason: string | null;
  };
  stubs: string[];
}

export type AdbStatus =
  | { state: "found"; source: "config" | "path" | "sdk"; version: string }
  | { state: "absent" }
  | { state: "adb_config_invalid" };

/** Aparelho USB visto pelo tracker (F5-T02); nunca traz o serial completo. */
export interface UsbDeviceInfo {
  serialShort: string;
  /** `device` | `unauthorized` | `offline` | `no_permissions` | estado cru do adb. */
  state: string;
  model: string | null;
  product: string | null;
  transportId: number | null;
}

export interface AdbDevicesSnapshot {
  status: string;
  restartCount: number;
  lastOutcome: string;
  history: { atMs: number; code: string }[];
  devices: UsbDeviceInfo[];
}

export interface AdbDevicesEvent {
  devices: UsbDeviceInfo[];
}

/** Ciclo de vida do aparelho (F5-T05, evento `usb-lifecycle`); sem serial completo. */
export interface UsbLifecycleEvent {
  serialShort: string;
  /** `registered` (conectado) | `reconnecting` (desconectado) | `removed` (prazo). */
  state: "registered" | "reconnecting" | "removed";
}

/** Gatilho do auto-conectar (F5-T11, evento `usb-auto-connect`); sem serial completo. */
export interface UsbAutoConnectEvent {
  serialShort: string;
}

export interface VcamStateInfo {
  state: "not_registered" | "registered" | "in_use" | "error";
  errorCode: string | null;
  consumers: number;
}

export type VcamFixCode = "ok" | "cancelled" | "failed" | "timeout_running" | "installer_not_found" | "busy";

export interface VcamFixResult {
  code: VcamFixCode;
  exitCode?: number | null;
}

export type ConnectionState =
  | "listening"
  | "altPort"
  | "connecting"
  | "streaming"
  | "pending"
  | "idle"
  | "reconnecting"
  | "error"
  | "audioConnected";

/** `caps.cameras[].controls` (protocolo 1.2); cada bloco é opcional. */
export interface CameraControlsCaps {
  zoom?: { min: number; max: number; step: number; lenses: { kind: string; from: number }[] };
  ev?: { min: number; max: number; step: number };
  aeLock?: boolean;
  focus?: { tap: boolean; lock: boolean; noFocusLenses: string[] };
}

/** `get_preview_geometry`: geometria do último quadro da prévia (F10-T11). */
export interface PreviewGeometry {
  frameWidth: number;
  frameHeight: number;
  /** Giro horário total (rotationHint + rotação do usuário). */
  rotationTotal: number;
  mirror: boolean;
  cover: boolean;
}

export interface CameraCapsInfo {
  facing: string;
  modes: { w: number; h: number; fps: number[] }[];
  controls?: CameraControlsCaps;
}

export interface ConnectionEvent {
  state: ConnectionState;
  sessionId: string | null;
  deviceId: string | null;
  name: string | null;
  model: string | null;
  transport: "tcp" | null;
  ip: string | null;
  errorCode: string | null;
  requestedPort: number | null;
  effectivePort: number | null;
  caps?: { cameras: CameraCapsInfo[]; concurrent?: boolean } | null;
}

export interface StatsEvent {
  sessionId: string;
  fps: number;
  bitrateKbps: number;
  rttMs: number | null;
  lost: number;
}

export const DECODE_RECOVERED_EVENT = "session://decode-recovered";

export interface PendingApprovalEvent {
  requestId: number;
  deviceId: string;
  name: string;
  model: string;
  ip: string;
  timeoutS: number;
}

export type ApprovalMode = "once" | "always";
export type EventHandler<T> = (payload: T) => void;

export interface TauriAdapter {
  invoke<T>(command: string, args?: Record<string, unknown>): Promise<T>;
  listen<T>(event: string, handler: EventHandler<T>): Promise<UnlistenFn>;
}

export interface TauriClient {
  invoke<T>(command: string, args?: Record<string, unknown>): Promise<T>;
  listen<T>(event: string, handler: EventHandler<T>): Promise<UnlistenFn>;
  getConnectionInfo(): Promise<ConnectionInfo>;
  regenerateToken(): Promise<string>;
  approve(requestId: number, mode: ApprovalMode): Promise<void>;
  reject(requestId: number): Promise<void>;
  listTrusted(): Promise<TrustedDevice[]>;
  revokeTrusted(deviceId: string): Promise<boolean>;
  getHealth(): Promise<HealthInfo>;
  restartServer(): Promise<void>;
  getVcamState(): Promise<VcamStateInfo>;
  fixVcam(): Promise<VcamFixResult>;
  getAdbStatus(): Promise<AdbStatus>;
  setAdbPath(path: string | null): Promise<AdbStatus>;
  getAdbDevices(): Promise<AdbDevicesSnapshot>;
  adbConnect(serialShortId: string): Promise<void>;
  /** F5-T11: liga/desliga "Conectar automaticamente ao plugar" no backend. */
  setUsbAutoConnect(enabled: boolean): Promise<void>;
  onConnection(handler: EventHandler<ConnectionEvent>): Promise<UnlistenFn>;
  onStats(handler: EventHandler<StatsEvent>): Promise<UnlistenFn>;
  onPendingApproval(handler: EventHandler<PendingApprovalEvent>): Promise<UnlistenFn>;
  onHealthChanged(handler: EventHandler<HealthInfo>): Promise<UnlistenFn>;
  onAdbDevices(handler: EventHandler<AdbDevicesEvent>): Promise<UnlistenFn>;
  onUsbLifecycle(handler: EventHandler<UsbLifecycleEvent>): Promise<UnlistenFn>;
  onUsbAutoConnect(handler: EventHandler<UsbAutoConnectEvent>): Promise<UnlistenFn>;
}

export function createTauriClient(adapter: TauriAdapter): TauriClient {
  return {
    invoke: (command, args) => adapter.invoke(command, args),
    listen: (event, handler) => adapter.listen(event, handler),
    getConnectionInfo: () => adapter.invoke("get_connection_info"),
    regenerateToken: () => adapter.invoke("regenerate_token"),
    approve: (requestId, mode) => adapter.invoke("approve", { requestId, mode }),
    reject: (requestId) => adapter.invoke("reject", { requestId }),
    listTrusted: () => adapter.invoke("list_trusted"),
    revokeTrusted: (deviceId) => adapter.invoke("revoke_trusted", { deviceId }),
    getHealth: () => adapter.invoke("get_health"),
    restartServer: () => adapter.invoke("restart_server"),
    getVcamState: () => adapter.invoke("vcam_state"),
    fixVcam: () => adapter.invoke("vcam_fix"),
    getAdbStatus: () => adapter.invoke("adb_status"),
    setAdbPath: (path) => adapter.invoke("set_adb_path", { path }),
    getAdbDevices: () => adapter.invoke("adb_devices"),
    adbConnect: (serialShortId) => adapter.invoke("adb_connect", { serialShortId }),
    setUsbAutoConnect: (enabled) => adapter.invoke("set_usb_auto_connect", { enabled }),
    onConnection: (handler) => adapter.listen("session://connection", handler),
    onStats: (handler) => adapter.listen("session://stats", handler),
    onPendingApproval: (handler) => adapter.listen("trust://pending", handler),
    onHealthChanged: (handler) => adapter.listen("health://changed", handler),
    onAdbDevices: (handler) => adapter.listen("adb-devices", handler),
    onUsbLifecycle: (handler) => adapter.listen("usb-lifecycle", handler),
    onUsbAutoConnect: (handler) => adapter.listen("usb-auto-connect", handler),
  };
}

export interface MockTauriAdapter extends TauriAdapter {
  emit<T>(event: string, payload: T): void;
}

export function createMockTauriAdapter(): MockTauriAdapter {
  const listeners = new Map<string, Set<EventHandler<unknown>>>();
  const adapter: MockTauriAdapter = {
    async invoke<T>(command: string): Promise<T> {
      const responses: Record<string, unknown> = {
        get_connection_info: {
          port: 48650,
          effectivePort: 48650,
          interfaces: [{ name: "mock", ip: "127.0.0.1", isVirtual: false }],
          qrcodeUri:
            "localcamera://connect?v=1&hosts=127.0.0.1&port=48650&token=00000000000000000000000000000000&pc=mock-pc&name=LocalCamera%20mock",
          pairCodeMasked: "0000••••",
          pcId: "mock-pc",
          name: "LocalCamera mock",
        },
        regenerate_token: "0000••••",
        approve: undefined,
        reject: undefined,
        list_trusted: [],
        revoke_trusted: false,
        get_health: {
          server: { state: "listening", port: 48650, effectivePort: 48650 },
          discovery: { state: "active", reason: null },
          stubs: ["em breve"],
        },
        restart_server: undefined,
        vcam_state: { state: "not_registered", errorCode: null, consumers: 0 },
        vcam_fix: { code: "failed", exitCode: null }, // mock: nunca abre UAC
        adb_status: { state: "absent" },
        set_adb_path: { state: "absent" },
        adb_devices: { status: "tracking", restartCount: 0, lastOutcome: "", history: [], devices: [] },
        adb_connect: undefined,
        set_usb_auto_connect: undefined,
      };
      if (!(command in responses)) {
        throw new Error("Unsupported LocalCamera mock command");
      }
      return responses[command] as T;
    },
    async listen<T>(event: string, handler: EventHandler<T>): Promise<UnlistenFn> {
      const handlers = listeners.get(event) ?? new Set<EventHandler<unknown>>();
      handlers.add(handler as EventHandler<unknown>);
      listeners.set(event, handlers);
      return () => {
        handlers.delete(handler as EventHandler<unknown>);
        if (handlers.size === 0) listeners.delete(event);
      };
    },
    emit<T>(event: string, payload: T): void {
      for (const handler of listeners.get(event) ?? []) handler(payload);
    },
  };
  return adapter;
}

const realAdapter: TauriAdapter = {
  invoke: <T>(command: string, args?: Record<string, unknown>) =>
    tauriInvoke<T>(command, args),
  listen: async <T>(event: string, handler: EventHandler<T>) =>
    tauriListen<T>(event, (tauriEvent) => handler(tauriEvent.payload)),
};

const defaultAdapter =
  typeof window !== "undefined" && "__TAURI_INTERNALS__" in window
    ? realAdapter
    : createMockTauriAdapter();

export const tauri = createTauriClient(defaultAdapter);
