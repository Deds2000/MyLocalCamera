// F2-T03 — Máquina de estados da conexão (mínimo da Fase 2, cf. protocolo §12).
//
// O estado vem de um reducer local: o fio para o plugin Kotlin (F2-T13)
// despachará os MESMOS a partir dos eventos nativos
// (connectionChanged, stateChanged, stats, error). Nada de texto da rede
// entra na UI: `reason` é sempre mapeado por código (UT-2.09).

import {
  parsePairingUri,
  type CameraControlsCaps,
  type ControlsState,
} from "@localcamera/shared/protocol";

/* ------------------------------ tipos ------------------------------ */

export type PermissionKind = "camera" | "mic" | "notifications";
export type PermissionStatus = "unknown" | "granted" | "denied";

export interface Permissions {
  camera: PermissionStatus;
  mic: PermissionStatus;
  notifications: PermissionStatus;
}

/** Alvo de conexão exibido na UI. `rawUri` carrega o token (segredo):
 *  fica apenas em memória — nunca logar nem renderizar. */
export interface Target {
  /** Nome para exibição (nunca contém segredo). */
  name: string;
  host: string | null;
  port: number | null;
  /** URI bruta do QR/deep link (`null` quando o alvo foi digitado). */
  rawUri: string | null;
  /** Código de pareamento digitado na tela Manual (`null` em QR/deep link). */
  token: string | null;
  /** ID do PC salvo; quando presente, o plugin autentica com a `deviceKey`. */
  pcId?: string;
}

export interface KnownPc {
  pcId: string;
  name: string;
  host: string;
  port: number;
  lastSeenMs: number | null;
}

export interface StreamStats {
  fps: number | null;
  bitrateKbps: number | null;
  rttMs: number | null;
  dropped: number;
}

export interface StreamWarnings {
  slow: boolean;
  hot: boolean;
  battery: boolean;
}

export type CameraMode = "back" | "front";

/**
 * F5-T09 — etapas da cadeia de reconexão (mDNS → últimos hosts → falhou).
 * Mesmo vocabulário do evento nativo `reconnectStage` e das chaves
 * `mobile.reconnect.*`; a UI traduz por código, nunca texto da rede.
 */
export type ReconnectStageCode = "discovery" | "lastAddresses" | "failed";

/** Códigos válidos de `RECONNECT_PROGRESS` (guarda em runtime: o evento
 *  nativo é entrada não confiável — só estes três são aceitos). */
export const RECONNECT_STAGES: readonly ReconnectStageCode[] = [
  "discovery",
  "lastAddresses",
  "failed",
];

export interface StreamInfo {
  camera: CameraMode;
  /** Espelho de `audio.enabled` do STATE (a UI não guarda booleano próprio). */
  mic: boolean;
  /** F8-T07: último código de erro de áudio do celular (`mic_denied`, `capture_failed`); `null` = sem aviso. */
  audioError: string | null;
  mirror: boolean;
  rotation: number;
  caps: { concurrent: boolean };
  stats: StreamStats;
  warnings: StreamWarnings;
  /** F6-T06: câmera/encoder em reconfiguração (spinner). */
  reconfiguring: boolean;
  /** F6-T06: instante da última recusa de configuração; `null` = sem aviso. */
  rejectedAt: number | null;
  /** F10-T09: controles anunciados por face (`caps.cameras[].controls`); ausente = sem controles. */
  controlsCaps: Partial<Record<CameraMode, CameraControlsCaps>>;
  /** F10-T09: `STATE.controls` da câmera ativa (fonte única; `null` = celular antigo/sem sessão). */
  controls: ControlsState | null;
}

export type Connection =
  | { kind: "idle" }
  | { kind: "connecting"; target: Target; at: number }
  | { kind: "pending"; target: Target; timeoutS: number }
  | { kind: "streaming"; target: Target }
  | { kind: "reconnecting"; target: Target; stage?: ReconnectStageCode }
  | {
      kind: "error";
      reason: string;
      target: Target | null;
      versions?: { phone: string; pc: string };
      versionSide?: "phone" | "pc";
    };

export type Route = "home" | "scan" | "manual" | "knownPcs";
export type Sheet = "settings";

export interface Settings {
  /** "Continuar transmitindo com a tela apagada" (padrão ligado, §3.11). */
  background: boolean;
  keepScreenOn: boolean;
}

export interface AppState {
  connection: Connection;
  permissions: Permissions;
  /** `true` após o usuário concluir a tela de permissões (§3.3). */
  permissionsDone: boolean;
  /** Navegação local (só tem efeito em `idle`). */
  route: Route;
  /** Sheet aberto (o botão voltar o fecha — §3.1). */
  sheet: Sheet | null;
  knownPcs: KnownPc[];
  settings: Settings;
  stream: StreamInfo;
}

/* ------------------------------ ações ------------------------------ */

export type AppAction =
  | { type: "PERMISSION"; kind: PermissionKind; status: PermissionStatus }
  | { type: "PERMISSIONS_DONE" }
  | { type: "CONNECT"; target: Target; at: number }
  | { type: "PENDING"; timeoutS: number }
  | { type: "STREAMING" }
  | { type: "RECONNECTING" }
  | { type: "RECONNECT_PROGRESS"; stage: ReconnectStageCode }
  | {
      type: "ERROR";
      reason: string;
      versions?: { phone: string; pc: string };
      versionSide?: "phone" | "pc";
    }
  | { type: "GO_HOME" }
  | { type: "ROUTE"; route: Route }
  | { type: "SHEET_OPEN"; sheet: Sheet }
  | { type: "SHEET_CLOSE" }
  | { type: "STATS"; stats?: Partial<StreamStats>; warnings?: Partial<StreamWarnings> }
  | { type: "CAMERA"; camera: CameraMode }
  /** Pedido do usuário: o provider o envia ao plugin; o valor só muda quando o STATE confirmar. */
  | { type: "MIC_REQUEST"; enabled: boolean }
  | { type: "AUDIO_STATE"; enabled: boolean }
  | { type: "AUDIO_ERROR"; code: string | null }
  | { type: "MIRROR" }
  | { type: "ROTATE" }
  | { type: "PRESENTATION"; camera: "front" | "back"; mirror: boolean; rotation: number }
  | { type: "CAPS"; concurrent: boolean }
  | { type: "CONTROLS_CAPS"; caps: Partial<Record<CameraMode, CameraControlsCaps>> }
  | { type: "CONTROLS_STATE"; controls: ControlsState | null }
  | { type: "RECONFIGURING"; active: boolean }
  | { type: "SETTING_REJECTED"; at: number | null }
  | { type: "SETTINGS"; patch: Partial<Settings> }
  | { type: "KPC_ADD"; pc: KnownPc }
  | { type: "KPC_REPLACE"; pcs: KnownPc[] }
  | { type: "KPC_FORGET"; pcId: string };

export const initialState: AppState = {
  connection: { kind: "idle" },
  permissions: { camera: "unknown", mic: "unknown", notifications: "unknown" },
  permissionsDone: false,
  route: "home",
  sheet: null,
  knownPcs: [],
  settings: { background: true, keepScreenOn: false },
  stream: {
    camera: "back",
    mic: true,
    audioError: null,
    mirror: false,
    rotation: 0,
    caps: { concurrent: false },
    stats: { fps: null, bitrateKbps: null, rttMs: null, dropped: 0 },
    warnings: { slow: false, hot: false, battery: false },
    reconfiguring: false,
    rejectedAt: null,
    controlsCaps: {},
    controls: null,
  },
};

export function reducer(state: AppState, action: AppAction): AppState {
  switch (action.type) {
    case "PERMISSION":
      return { ...state, permissions: { ...state.permissions, [action.kind]: action.status } };
    case "PERMISSIONS_DONE":
      return { ...state, permissionsDone: true };
    case "CONNECT":
      return {
        ...state,
        connection: { kind: "connecting", target: action.target, at: action.at },
        route: "home",
      };
    case "PENDING":
      return state.connection.kind === "connecting"
        ? {
            ...state,
            connection: {
              kind: "pending",
              target: state.connection.target,
              timeoutS: action.timeoutS,
            },
          }
        : state;
    case "STREAMING": {
      const conn = state.connection;
      if (conn.kind === "connecting" || conn.kind === "pending" || conn.kind === "reconnecting") {
        return { ...state, connection: { kind: "streaming", target: conn.target } };
      }
      return state;
    }
    case "RECONNECTING":
      return state.connection.kind === "streaming"
        ? { ...state, connection: { kind: "reconnecting", target: state.connection.target } }
        : state;
    case "RECONNECT_PROGRESS": {
      // F5-T09: etapa da cadeia de reconexão na sobreposição (§3.8). Só em
      // reconexão e só códigos conhecidos — o evento nativo é entrada não
      // confiável (nunca texto da rede).
      const conn = state.connection;
      if (conn.kind !== "reconnecting") return state;
      if (!RECONNECT_STAGES.includes(action.stage)) return state;
      if (conn.stage === action.stage) return state;
      return { ...state, connection: { ...conn, stage: action.stage } };
    }
    case "ERROR": {
      const conn = state.connection;
      const target = conn.kind === "idle" ? null : conn.target;
      return {
        ...state,
        connection: {
          kind: "error",
          reason: action.reason,
          target,
          versions: action.versions,
          versionSide: action.versionSide,
        },
      };
    }
    case "GO_HOME":
      return {
        ...state,
        connection: { kind: "idle" },
        route: "home",
        stream: { ...state.stream, controls: null },
      };
    case "ROUTE":
      return state.connection.kind === "idle" ? { ...state, route: action.route } : state;
    case "SHEET_OPEN":
      return { ...state, sheet: action.sheet };
    case "SHEET_CLOSE":
      return { ...state, sheet: null };
    case "STATS":
      return {
        ...state,
        stream: {
          ...state.stream,
          stats: { ...state.stream.stats, ...action.stats },
          warnings: { ...state.stream.warnings, ...action.warnings },
        },
      };
    case "CAMERA":
      return { ...state, stream: { ...state.stream, camera: action.camera } };
    case "MIC_REQUEST":
      return state;
    case "AUDIO_STATE":
      return {
        ...state,
        stream: {
          ...state.stream,
          mic: action.enabled,
          audioError: action.enabled ? state.stream.audioError : null,
        },
      };
    case "AUDIO_ERROR":
      return { ...state, stream: { ...state.stream, audioError: action.code } };
    case "MIRROR":
      return { ...state, stream: { ...state.stream, mirror: !state.stream.mirror } };
    case "ROTATE":
      return {
        ...state,
        stream: { ...state.stream, rotation: (state.stream.rotation + 90) % 360 },
      };
    case "CONTROLS_CAPS":
      return { ...state, stream: { ...state.stream, controlsCaps: action.caps } };
    case "CONTROLS_STATE":
      return { ...state, stream: { ...state.stream, controls: action.controls } };
    case "PRESENTATION":
      return { ...state, stream: { ...state.stream, camera: action.camera, mirror: action.mirror, rotation: action.rotation } };
    case "RECONFIGURING":
      return { ...state, stream: { ...state.stream, reconfiguring: action.active } };
    case "SETTING_REJECTED":
      return { ...state, stream: { ...state.stream, rejectedAt: action.at } };
    case "CAPS":
      return {
        ...state,
        stream: { ...state.stream, caps: { ...state.stream.caps, concurrent: action.concurrent } },
      };
    case "SETTINGS":
      return { ...state, settings: { ...state.settings, ...action.patch } };
    case "KPC_ADD": {
      // O último adicionado fica por último ("último usado" na Home).
      const rest = state.knownPcs.filter((p) => p.pcId !== action.pc.pcId);
      return { ...state, knownPcs: [...rest, action.pc] };
    }
    case "KPC_REPLACE":
      return { ...state, knownPcs: action.pcs };
    case "KPC_FORGET":
      return { ...state, knownPcs: state.knownPcs.filter((p) => p.pcId !== action.pcId) };
  }
}

/* ----------------------- roteamento derivado ------------------------ */

export type ScreenId =
  | "permissions"
  | "home"
  | "scan"
  | "manual"
  | "knownPcs"
  | "connecting"
  | "awaiting"
  | "streaming"
  | "error";

/** Tela exibida derivada do estado (tabela ui/mobile.md §3.1). */
export function selectScreen(state: AppState): ScreenId {
  if (state.permissions.camera !== "granted" || !state.permissionsDone) return "permissions";
  switch (state.connection.kind) {
    case "idle":
      return state.route;
    case "connecting":
      return "connecting";
    case "pending":
      return "awaiting";
    case "streaming":
    case "reconnecting":
      return "streaming";
    case "error":
      return "error";
  }
}

/* --------------------- erros: razão → i18n -------------------------- */

/** Remove o prefixo de origem adicionado pelo serviço nativo antes de mapear o código da UI. */
export function errorReasonFromEventCode(code: string): string {
  if (code.startsWith("denied_")) return code.slice("denied_".length);
  if (code.startsWith("bye_")) return code.slice("bye_".length);
  return code;
}

export type ErrorCase = "badToken" | "notApproved" | "revoked" | "busy" | "version" | "generic";

/** Mapeia o código `reason` (WELCOME recusado / BYE) para o caso de erro da
 *  UI. É por CÓDIGO, nunca por texto da rede: qualquer razão desconhecida
 *  cai no `generic` (UT-2.09). */
export function reasonToI18nKey(reason: string): ErrorCase {
  switch (reason) {
    case "bad_token":
      return "badToken";
    case "not_approved":
      return "notApproved";
    case "revoked":
      return "revoked";
    case "busy":
      return "busy";
    case "version_mismatch":
      return "version";
    default:
      // timeout, protocol_error, bad_audio_ticket e qualquer string vinda
      // da rede que não seja um código conhecido.
      return "generic";
  }
}

/** Chave da explicação da tela de erro definitivo (§3.10). */
export function errorBodyKey(reason: string, versionSide: "phone" | "pc" = "phone"): string {
  switch (reason) {
    case "bad_token":
      return "common.errors.bad_token";
    case "not_approved":
      return "common.errors.not_approved";
    case "revoked":
      return "common.errors.revoked";
    case "busy":
      return "common.errors.busy";
    case "version_mismatch":
      return versionSide === "pc"
        ? "common.errors.version_mismatch.pc"
        : "common.errors.version_mismatch.phone";
    default:
      return "common.errors.generic";
  }
}

/* ------------------------- botão voltar ----------------------------- */

export type BackAction =
  | { kind: "closeSheet" }
  | { kind: "exitApp" }
  | { kind: "goHome" }
  | { kind: "cancelAndHome" }
  | { kind: "minimizeApp" }
  | { kind: "confirmStop" };

/** Comportamento do botão voltar por tela (tabela §3.1). */
export function backAction(state: AppState): BackAction {
  if (state.sheet) return { kind: "closeSheet" };
  switch (state.connection.kind) {
    case "idle": {
      const onPermissions = state.permissions.camera !== "granted" || !state.permissionsDone;
      if (onPermissions || state.route === "home") return { kind: "exitApp" };
      return { kind: "goHome" };
    }
    case "connecting":
    case "pending":
      return { kind: "cancelAndHome" };
    case "streaming":
    case "reconnecting":
      return state.settings.background ? { kind: "minimizeApp" } : { kind: "confirmStop" };
    case "error":
      return { kind: "goHome" };
  }
}

/* --------------------------- alvos (targets) ------------------------ */

/** Alvo a partir da URI bruta (QR/deep link). O parse serve só para o nome
 *  de exibição; a validação completa é o parser Kotlin (F2-T05a). */
export function targetFromRawUri(raw: string): Target {
  const res = parsePairingUri(raw);
  if (res.ok) {
    return {
      name: res.value.name || res.value.pc,
      host: res.value.hosts[0] ?? null,
      port: res.value.port,
      rawUri: raw,
      token: null,
    };
  }
  return { name: "", host: null, port: null, rawUri: raw, token: null };
}

/** Alvo digitado na tela Manual. */
export function manualTarget(host: string, port: number, token: string): Target {
  return { name: host, host, port, rawUri: null, token };
}

/** Alvo de um PC salvo: a autenticação usa o `pcId`/deviceKey nativo. */
export function knownPcTarget(pc: KnownPc): Target {
  return {
    name: pc.name,
    host: pc.host,
    port: pc.port,
    rawUri: null,
    token: null,
    pcId: pc.pcId,
  };
}
