import type { StoreApi } from "zustand/vanilla";
import { appStore, type AppStore } from "@/store";
import { getPath, type CameraStateEvent, type Pending } from "@/store/camera-reconcile";
import type { UserRotation } from "@/store/ui";
import { setCameraValues } from "./camera-api";

export type Facing = "back" | "front";
const rotations: UserRotation[] = [0, 90, 180, 270];

function read(state: CameraStateEvent | null, pending: Pending, key: string): unknown {
  const entry = pending[key];
  return entry ? entry.value : getPath(state, key);
}

export function activeFacing(state: CameraStateEvent | null, pending: Pending): Facing {
  return read(state, pending, "camera.active") === "front" ? "front" : "back";
}

type CameraView = Pick<AppStore, "cameraState" | "cameraPending">;

export function selectMirror(view: CameraView): boolean {
  const face = activeFacing(view.cameraState, view.cameraPending);
  return read(view.cameraState, view.cameraPending, `presentation.mirror.${face}`) === true;
}

export function selectRotation(view: CameraView): UserRotation {
  const face = activeFacing(view.cameraState, view.cameraPending);
  const value = read(view.cameraState, view.cameraPending, `presentation.rotation.${face}`);
  return rotations.find((rotation) => rotation === value) ?? 0;
}

/**
 * Há espelho/rotação da câmera ativa enviado e ainda não confirmado? Só nesse
 * intervalo o preview sobrepõe o valor dos quadros: fora dele o decoder já
 * aplica o STATE conforme a câmera de cada quadro, e impor o da câmera ativa
 * viraria a imagem da câmera antiga durante uma troca.
 */
export function selectPresentationPending(view: CameraView): boolean {
  if ("camera.active" in view.cameraPending) return false;
  const face = activeFacing(view.cameraState, view.cameraPending);
  return `presentation.mirror.${face}` in view.cameraPending
    || `presentation.rotation.${face}` in view.cameraPending;
}

export function setMirror(value: boolean, store: StoreApi<AppStore> = appStore): Promise<boolean> {
  const { cameraState, cameraPending } = store.getState();
  const face = activeFacing(cameraState, cameraPending);
  return setCameraValues([{ key: `presentation.mirror.${face}`, value }], store);
}

export function setRotation(value: UserRotation, store: StoreApi<AppStore> = appStore): Promise<boolean> {
  const { cameraState, cameraPending } = store.getState();
  const face = activeFacing(cameraState, cameraPending);
  return setCameraValues([{ key: `presentation.rotation.${face}`, value }], store);
}

export function toggleMirror(store: StoreApi<AppStore> = appStore): Promise<boolean> {
  return setMirror(!selectMirror(store.getState()), store);
}

export function rotateNext(store: StoreApi<AppStore> = appStore): Promise<boolean> {
  const current = selectRotation(store.getState());
  return setRotation(rotations[(rotations.indexOf(current) + 1) % rotations.length]!, store);
}