// F6-T03: slice do STATE da câmera com reconciliação por rev (otimista +
// pendências + rejeições). O valor mostrado na tela é
// `effectiveCameraValue(chave)` = pendente ?? espelho do STATE.
import type { AppGet, AppSet } from "./types";
import {
  addPending, expire, getPath, reduceState,
  type CameraStateEvent, type Pending, type Rejected, type SetItem,
} from "./camera-reconcile";
import type { CameraCapsInfo } from "@/lib/tauri";

export type { CameraStateEvent, Rejected, SetItem } from "./camera-reconcile";

export interface CameraSlice {
  cameraState: CameraStateEvent | null;
  lastRev: number;
  cameraPending: Pending;
  /** F6-T05: câmeras/modos do aparelho (do `SessionStarted`); base das opções de resolução/fps. */
  cameraCaps: CameraCapsInfo[];
  /** F6-T09: últimas 20 rejeições, para o diagnóstico; sobrevive à queda da sessão. */
  recentRejections: { at: number; key: string; reason: string }[];
  /** Aviso para o toast (código fora de componente não chama `t()`). */
  cameraNotice: { code: "settingRejected" | "settingNotSent"; at: number } | null;
  /** Devolve as rejeições deste STATE, para quem chama mostrar o toast. */
  applyCameraState: (event: CameraStateEvent) => Rejected[];
  markCameraPending: (items: SetItem[], now: number) => void;
  expireCameraPending: (now: number) => void;
  resetCameraSession: () => void;
  setCameraCaps: (caps: CameraCapsInfo[]) => void;
  effectiveCameraValue: (key: string) => unknown;
  notifyCamera: (code: "settingRejected" | "settingNotSent") => void;
}

export function createCameraSlice(set: AppSet, get: AppGet): CameraSlice {
  return {
    cameraState: null,
    lastRev: -1,
    cameraPending: {},
    cameraCaps: [],
    cameraNotice: null,
    recentRejections: [],
    applyCameraState: (event) => {
      const { cameraState, lastRev, cameraPending } = get();
      const { next, rejected } = reduceState({ cameraState, lastRev, pending: cameraPending }, event);
      set({ cameraState: next.cameraState, lastRev: next.lastRev, cameraPending: next.pending });
      if (rejected.length > 0) {
        const at = Date.now();
        const added = rejected.map(({ key, reason }) => ({ at, key, reason }));
        set({ recentRejections: [...get().recentRejections, ...added].slice(-20) });
      }
      return rejected;
    },
    markCameraPending: (items, now) => set({ cameraPending: addPending(get().cameraPending, items, now) }),
    expireCameraPending: (now) => {
      const next = expire(get().cameraPending, now);
      if (next !== get().cameraPending) set({ cameraPending: next });
    },
    resetCameraSession: () => set({ cameraState: null, lastRev: -1, cameraPending: {}, cameraCaps: [], cameraNotice: null }),
    setCameraCaps: (caps) => set({ cameraCaps: caps }),
    effectiveCameraValue: (key) => {
      const entry = get().cameraPending[key];
      return entry ? entry.value : getPath(get().cameraState, key);
    },
    notifyCamera: (code) => set({ cameraNotice: { code, at: Date.now() } }),
  };
}
