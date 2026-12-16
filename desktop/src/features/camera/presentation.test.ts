import { describe, expect, it } from "vitest";
import { activeFacing, selectMirror, selectRotation } from "./presentation";
import type { CameraStateEvent, Pending } from "@/store/camera-reconcile";

type CameraView = { cameraState: CameraStateEvent | null; cameraPending: Pending };

function cameraState(
  active: "back" | "front",
  mirror: { back: boolean; front: boolean },
  rotation: { back: number; front: number },
): CameraStateEvent {
  return {
    rev: 1,
    camera: { mode: "single", active },
    video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8_000 },
    presentation: { mirror, rotation },
    audio: { enabled: false, gain: 1 },
  };
}

describe("presentation selectors (F6-T04)", () => {
  it("câmera ativa front lê presentation.mirror.front", () => {
    const view: CameraView = {
      cameraState: cameraState("front", { back: false, front: true }, { back: 0, front: 0 }),
      cameraPending: {},
    };
    expect(activeFacing(view.cameraState, view.cameraPending)).toBe("front");
    expect(selectMirror(view)).toBe(true);
  });

  it("câmera ativa back lê a rotação da traseira, não a da frontal", () => {
    const view: CameraView = {
      cameraState: cameraState("back", { back: false, front: false }, { back: 0, front: 90 }),
      cameraPending: {},
    };
    expect(activeFacing(view.cameraState, view.cameraPending)).toBe("back");
    expect(selectRotation(view)).toBe(0);
  });

  it("pendente de espelho sobrepõe o snapshot do STATE", () => {
    const view: CameraView = {
      cameraState: cameraState("back", { back: false, front: false }, { back: 0, front: 0 }),
      cameraPending: { "presentation.mirror.back": { value: true, sentAt: Date.now() } },
    };
    expect(selectMirror(view)).toBe(true);
  });

  it("pendente de camera.active já lê os valores da frontal", () => {
    const view: CameraView = {
      // snapshot: back espelhado (true), frontal não (false), rotações 90/0.
      cameraState: cameraState("back", { back: true, front: false }, { back: 90, front: 0 }),
      cameraPending: { "camera.active": { value: "front", sentAt: Date.now() } },
    };
    // O pendente de camera.active troca a face lida para a frontal (mirror=false).
    expect(activeFacing(view.cameraState, view.cameraPending)).toBe("front");
    expect(selectMirror(view)).toBe(false);
  });
});