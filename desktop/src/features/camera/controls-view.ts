// F10-T11: visão derivada (caps da câmera ativa + STATE.controls) para UI e toque na prévia.
import { useMemo } from "react";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { getPath, type ControlsState } from "@/store/camera-reconcile";
import type { CameraControlsCaps } from "@/lib/tauri";
import type { AppStore } from "@/store";
import { activeFacing } from "./presentation";

export interface ControlsView {
  caps: CameraControlsCaps | undefined;
  state: ControlsState | undefined;
  /** Lente ativa sem foco ajustável (ex.: ultra-ampla). */
  noFocusLens: boolean;
  /** O toque na prévia pode focar agora (caps.focus.tap e lente com foco). */
  canTapFocus: boolean;
}

type View = Pick<AppStore, "cameraState" | "cameraPending" | "cameraCaps">;

export function deriveControlsView(s: View): ControlsView {
  const facing = activeFacing(s.cameraState, s.cameraPending);
  const caps = s.cameraCaps.find((camera) => camera.facing === facing)?.controls;
  const state = (getPath(s.cameraState, "controls") as ControlsState | undefined) ?? undefined;
  const noFocusLens = state !== undefined && (caps?.focus?.noFocusLenses ?? []).includes(state.lens);
  return {
    caps,
    state,
    noFocusLens,
    canTapFocus: caps?.focus?.tap === true && state !== undefined && !noFocusLens,
  };
}

export function useControlsView(store: StoreApi<AppStore>): ControlsView {
  const cameraState = useStore(store, (s) => s.cameraState);
  const cameraPending = useStore(store, (s) => s.cameraPending);
  const cameraCaps = useStore(store, (s) => s.cameraCaps);
  return useMemo(
    () => deriveControlsView({ cameraState, cameraPending, cameraCaps }),
    [cameraState, cameraPending, cameraCaps],
  );
}
