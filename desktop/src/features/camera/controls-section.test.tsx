// F10-T11: UT-10.08d (seção por caps) e UT-10.08f (paridade i18n das chaves novas).
import { renderWithProviders } from "@localcamera/shared/test";
import { fireEvent, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import en from "../../../../packages/shared/src/i18n/en.json";
import ptBR from "../../../../packages/shared/src/i18n/pt-BR.json";
import { createAppStore } from "@/store";
import type { CameraCapsInfo, ConnectionEvent } from "@/lib/tauri";
import type { CameraStateEvent } from "@/store/camera-reconcile";
import { CameraTab } from "./CameraTab";
import * as controlsApi from "./controls-api";

const streaming = (): ConnectionEvent => ({
  state: "streaming", sessionId: null, deviceId: null, name: null, model: null,
  transport: null, ip: null, errorCode: null, requestedPort: null, effectivePort: null,
});

const backControls: NonNullable<CameraCapsInfo["controls"]> = {
  zoom: { min: 0.5, max: 3, step: 0.05, lenses: [{ kind: "ultrawide", from: 0.5 }, { kind: "main", from: 1 }, { kind: "tele", from: 3 }] },
  ev: { min: -2, max: 2, step: 0.1 },
  aeLock: true,
  focus: { tap: true, lock: true, noFocusLenses: ["ultrawide"] },
};

function setup(opts: { controls?: CameraCapsInfo["controls"]; active?: "back" | "front"; lens?: string; withState?: boolean } = {}) {
  const store = createAppStore();
  const active = opts.active ?? "back";
  store.getState().applyConnectionEvent(streaming());
  const state: CameraStateEvent = {
    rev: 1,
    camera: { mode: "single", active },
    video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8000 },
    presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
    audio: { enabled: false, gain: 1 },
    ...(opts.withState === false ? {} : {
      controls: { zoom: 1, lens: opts.lens ?? "main", ev: 0, aeLock: false, focus: { mode: "auto" as const } },
    }),
  };
  store.getState().applyCameraState(state);
  store.getState().setCameraCaps([
    { facing: active, modes: [{ w: 1920, h: 1080, fps: [30] }], ...(opts.controls ? { controls: opts.controls } : {}) },
  ]);
  return store;
}

describe("ControlsSection (F10-T11)", () => {
  beforeEach(() => vi.useFakeTimers({ shouldAdvanceTime: true }));
  afterEach(() => {
    controlsApi.cancelPendingControls();
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it("UT-10.08d: 3 lentes mostram ticks 0,5 / 1 / 3 e os quatro controles", async () => {
    await renderWithProviders(<CameraTab store={setup({ controls: backControls })} />);
    expect(screen.getAllByTestId("zoom-tick").map((t) => t.textContent)).toEqual(["0,5×", "1×", "3×"]);
    expect(screen.getByRole("slider", { name: "Zoom" })).toBeInTheDocument();
    expect(screen.getByRole("slider", { name: "Exposição" })).toBeInTheDocument();
    expect(screen.getByRole("switch", { name: "Travar exposição" })).toBeInTheDocument();
    expect(screen.getByTestId("tap-hint")).toBeInTheDocument();
  });

  it("UT-10.08d: sem tele só aparecem os ticks anunciados; frontal sem toque", async () => {
    const front = { ...backControls, zoom: { min: 1, max: 3, step: 0.05, lenses: [{ kind: "main", from: 1 }] }, focus: { tap: false, lock: false, noFocusLenses: [] } };
    await renderWithProviders(<CameraTab store={setup({ controls: front, active: "front" })} />);
    expect(screen.getAllByTestId("zoom-tick").map((t) => t.textContent)).toEqual(["1×"]);
    expect(screen.queryByTestId("tap-hint")).toBeNull();
    expect(screen.queryByRole("radio", { name: "Travar" })).toBeNull();
  });

  it("UT-10.08d: celular antigo (sem caps.controls) esconde a seção", async () => {
    await renderWithProviders(<CameraTab store={setup()} />);
    expect(screen.queryByTestId("camera-controls")).toBeNull();
  });

  it("lente ultra-ampla desabilita foco com motivo", async () => {
    await renderWithProviders(<CameraTab store={setup({ controls: backControls, lens: "ultrawide" })} />);
    expect(screen.getByRole("group", { name: /Foco\. Esta lente tem foco fixo\./ })).toBeInTheDocument();
    expect(screen.getByRole("radio", { name: "Automático" })).toBeDisabled();
  });

  it("slider de zoom chama setZoom e tick envia a lente", async () => {
    const zoom = vi.spyOn(controlsApi, "setZoom").mockImplementation(() => undefined);
    await renderWithProviders(<CameraTab store={setup({ controls: backControls })} />);
    fireEvent.click(screen.getAllByTestId("zoom-tick")[2]!);
    expect(zoom).toHaveBeenCalledWith(3, expect.anything());
    expect(screen.getByTestId("zoom-value")).toHaveTextContent("3×");
  });

  it("UT-10.08f: paridade pt-BR x en das chaves de controles", () => {
    const keys = (o: unknown, p = ""): string[] =>
      Object.entries(o as Record<string, unknown>).flatMap(([k, v]) =>
        typeof v === "object" && v !== null ? keys(v, `${p}${k}.`) : [`${p}${k}`]);
    const pt = keys((ptBR as { desktop: { camera: { controls: unknown } } }).desktop.camera.controls).sort();
    const enKeys = keys((en as { desktop: { camera: { controls: unknown } } }).desktop.camera.controls).sort();
    expect(pt.length).toBeGreaterThan(10);
    expect(enKeys).toEqual(pt);
  });
});
