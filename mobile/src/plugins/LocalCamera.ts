// F2-T13/F2-T14 — Wrapper tipado do plugin Capacitor `LocalCamera`.
//
// Ponte JS ⇄ Kotlin (lado Kotlin: `app/plugin/LocalCameraPlugin.kt`,
// contrato auditado). Métodos de conexão/permissão + 5 eventos:
// - métodos: `getCapabilities`, `connect`, `disconnect`, `getState`,
//   `getKnownPcs`, `forgetPc`, `getPermissions`, `requestPermission`,
//   `openPermissionSettings`;
// - eventos: `connectionChanged`, `reconnectStage` (F5-T09), `stateChanged`,
//   `stats` (≤ 2 Hz) e `error` (**só códigos** — nunca texto da rede).
//
// `LocalCameraApi` é a interface injetável que o `AppProvider` consome via
// a prop opcional `localCamera` (mesmo padrão do `qrScanner`): nos testes
// injeta-se um fake (ver `AppProvider.stats.test.tsx`); em produção,
// `getLocalCamera()` devolve o plugin só quando ele existe no app nativo.
//
// Segredos: o `token` das opções de `connect` só é usado para invocar o
// plugin (a URI é montada no Kotlin, via intent interno) — nunca logado
// nem guardado aqui.

import { Capacitor, registerPlugin, type PluginListenerHandle } from "@capacitor/core";
import type { PermissionKind, ReconnectStageCode } from "@/state/connection";

/* -------------------------------- eventos ------------------------------- */

/** Máquina §12 — mesmo vocabulário do reducer local (`state/connection.ts`). */
export type ConnectionState =
  | "idle"
  | "connecting"
  | "pending"
  | "streaming"
  | "reconnecting"
  | "error";

export interface ConnectionChangedEvent {
  state: ConnectionState;
  /** Timeout de aprovação (segundos) — só quando `state === "pending"`. */
  timeoutS?: number;
  /** Nome do PC — só quando `state === "streaming"`. */
  pcName?: string;
}

export interface StateChangedEvent {
  /** Último JSON `STATE` com `rev` (F2-T11); `""` sem sessão ativa. */
  state: string;
}

export interface StatsEvent {
  fps: number;
  kbps: number;
  queueMs: number;
  rtt: number;
}

export interface ErrorEvent {
  /** Código do erro (nunca texto da rede); a UI mapeia para i18n por código. */
  code: string;
}

/** F8-T03: erro de áudio por código (`mic_denied`, `capture_failed`); não derruba a sessão. */
export interface AudioErrorEvent {
  code: string;
}

/**
 * F5-T09 — etapa da cadeia de reconexão (mDNS → últimos hosts → falhou).
 * Só o código; a UI traduz por `mobile.reconnect.*` (§3.8).
 */
export interface ReconnectStageEvent {
  stage: ReconnectStageCode;
}

/** Metadados não secretos de um PC autorizado a reconectar com `deviceKey`. */
export interface StoredKnownPc {
  pcId: string;
  name: string;
  hosts: string[];
  port: number;
  lastAccessed: number | null;
}

export type NativePermissionState = "granted" | "denied" | "prompt" | "prompt-with-rationale";

export interface NativePermissionStates {
  camera: NativePermissionState;
  mic: NativePermissionState;
  notifications: NativePermissionState;
}

/* -------------------------------- opções -------------------------------- */

/** Pareamento (QR/deep link; `pcId` opcional identifica o PC para retries)
 *  ou PC conhecido (`pcId` sozinho — auth por `deviceKey`, F2-T05). */
export type ConnectOptions =
  | { hosts: string[]; port: number; token: string; pcId?: string }
  | { pcId: string };

/* ------------------------------- interface ----------------------------- */

/** F6-T06: câmera/encoder em reconfiguração. */
export interface ReconfiguringEvent {
  active: boolean;
}

/** F7-T03: contadores da prévia nativa (diagnóstico/harness). */
export interface PreviewStats {
  wanted: boolean;
  available: boolean;
  sinkAttached: boolean;
  overlayVisible: boolean;
  rect: { x: number; y: number; w: number; h: number };
  /** Giro do usuário aplicado à prévia (graus). */
  rotation: number;
  mirrored: boolean;
  framesShown: number;
  /** ms desde o último quadro exibido; -1 se nenhum. */
  lastFrameAgeMs: number;
  framesAnalyzed: number;
  framesOffered: number;
}

/** F7-T03: disponibilidade da prévia nativa. */
export interface PreviewAvailabilityEvent {
  available: boolean;
}

export interface LocalCameraApi {
  /** `{caps}` — sonda do aparelho (F2-T06, JSON `caps` do HELLO). */
  getCapabilities(): Promise<{ caps: unknown }>;
  /**
   * Inicia a sessão. Recusas (códigos): `invalid_args`, `unknown_pc`,
   * `no_device_key`.
   */
  connect(opts: ConnectOptions): Promise<void>;
  /** Para a sessão (BYE + teardown no serviço). Idempotente. */
  disconnect(): Promise<void>;
  /** Solicita ao serviço ativo a câmera física desejada. */
  setCamera?(options: { facing: "back" | "front" }): Promise<void>;
  /** F8-T03: liga/desliga o áudio do celular (reducer nativo `audio.enabled`; publica STATE). */
  setAudioEnabled?(options: { enabled: boolean }): Promise<void>;
  /** Alterna a apresentação da câmera ativa no estado nativo e publica STATE. */
  setPresentation?(options: { control: "mirror" | "rotate" }): Promise<void>;
  /**
   * F10-T09: pedido de controle da câmera pelo mesmo reducer do SET do PC
   * (`controls.zoom|ev|aeLock|focus.mode|focus.tap`). O valor exibido volta pelo `STATE`.
   */
  setControl?(options: { key: string; value: number | boolean | string }): Promise<void>;
  /** F10-T09: liga/desliga o toque para focar na prévia nativa (desligado em lente/câmera sem foco). */
  setPreviewTapEnabled?(options: { enabled: boolean }): Promise<void>;
  /**
   * F7-T03: posiciona a prévia nativa. `x/y/width/height` em pixels do
   * aparelho (CSS × `devicePixelRatio`), relativos à WebView. `available`
   * é `false` quando a captura não aceitou a prévia (P7).
   */
  setPreviewRect?(options: {
    x: number;
    y: number;
    width: number;
    height: number;
  }): Promise<{ available: boolean } | void>;
  /** F7-T03: diagnóstico da prévia nativa (só números/booleanos). */
  getPreviewStats?(): Promise<PreviewStats>;
  /** F7-T03: esconde a prévia nativa (a captura não reinicia). */
  hidePreview?(): Promise<void>;
  /** F7-T03: giro do usuário na prévia (0/90/180/270; mesmo valor do STATE que o PC usa). */
  setPreviewRotation?(options: { degrees: number }): Promise<void>;
  /** F7-T03: espelha a prévia (Espelho da câmera ativa; Girar não se aplica). */
  setPreviewMirrored?(options: { mirrored: boolean }): Promise<void>;
  /** `{state}` — último JSON `STATE` com `rev`. */
  getState(): Promise<{ state: string }>;
  /** PCs com `deviceKey` persistida no Android Keystore. */
  getKnownPcs(): Promise<{ pcs: StoredKnownPc[] }>;
  /** Esquece o PC e remove sua `deviceKey` nativa. */
  forgetPc(options: { pcId: string }): Promise<void>;
  /** Consulta o estado real das permissões Android, sem persistir cópias em JS. */
  getPermissions(): Promise<NativePermissionStates>;
  /** Solicita uma permissão runtime específica. */
  requestPermission(options: { kind: PermissionKind }): Promise<{ status: NativePermissionState }>;
  /** Abre as configurações Android do app após uma recusa permanente. */
  openPermissionSettings(): Promise<void>;
  addListener(
    eventName: "connectionChanged",
    listenerFunc: (event: ConnectionChangedEvent) => void,
  ): Promise<PluginListenerHandle>;
  addListener(
    eventName: "reconnectStage", // F5-T09
    listenerFunc: (event: ReconnectStageEvent) => void,
  ): Promise<PluginListenerHandle>;
  /** F6-T06: câmera/encoder em reconfiguração. */
  addListener(
    eventName: "reconfiguring",
    listenerFunc: (event: ReconfiguringEvent) => void,
  ): Promise<PluginListenerHandle>;
  /** F7-T03: a prévia ficou (in)disponível (fallback P7). */
  addListener(
    eventName: "previewAvailability",
    listenerFunc: (event: PreviewAvailabilityEvent) => void,
  ): Promise<PluginListenerHandle>;
  addListener(
    eventName: "stateChanged",
    listenerFunc: (event: StateChangedEvent) => void,
  ): Promise<PluginListenerHandle>;
  addListener(
    eventName: "stats",
    listenerFunc: (event: StatsEvent) => void,
  ): Promise<PluginListenerHandle>;
  /** F8-T03: falha do áudio (só o código; a UI traduz por `mobile.stream.audioError.*`). */
  addListener(
    eventName: "audioError",
    listenerFunc: (event: AudioErrorEvent) => void,
  ): Promise<PluginListenerHandle>;
  addListener(
    eventName: "error",
    listenerFunc: (event: ErrorEvent) => void,
  ): Promise<PluginListenerHandle>;
}

export const LocalCamera: LocalCameraApi = registerPlugin<LocalCameraApi>("LocalCamera");

/**
 * Plugin só quando ele existe de fato no app nativo (registrado no
 * `capacitor.plugins.json`, regenerado pelo `cap sync` — não editar à mão).
 * Em web/jsdom (testes) devolve `null`: o `AppProvider` segue usando só o
 * reducer local.
 */
export function getLocalCamera(): LocalCameraApi | null {
  return Capacitor.isPluginAvailable("LocalCamera") ? LocalCamera : null;
}
