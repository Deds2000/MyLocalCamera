// F10-T09 — UT-10.08a/b: adaptação da UI aos caps e foco por lente.

import { fireEvent, screen } from "@testing-library/react";
import { renderWithProviders } from "@localcamera/shared/test";
import type { CameraControlsCaps, ControlsState } from "@localcamera/shared/protocol";
import { describe, expect, it, vi } from "vitest";
import { CameraControls } from "@/components/CameraControls";
import type { LocalCameraApi } from "@/plugins/LocalCamera";
import { AppProvider } from "@/state/AppProvider";
import { initialState, type AppState, type CameraMode } from "@/state/connection";

const BACK: CameraControlsCaps = {
  zoom: {
    min: 0.5,
    max: 3,
    step: 0.05,
    lenses: [
      { kind: "ultrawide", from: 0.5 },
      { kind: "main", from: 1 },
    ],
  },
  ev: { min: -2, max: 2, step: 0.1 },
  aeLock: true,
  focus: { tap: true, lock: true, noFocusLenses: ["ultrawide"] },
};
const FRONT: CameraControlsCaps = {
  zoom: { min: 1, max: 3, step: 0.05, lenses: [{ kind: "main", from: 1 }] },
  ev: { min: -2, max: 2, step: 0.1 },
  aeLock: true,
  focus: { tap: false, lock: false, noFocusLenses: [] },
};

function ctl(over: Partial<ControlsState> = {}): ControlsState {
  return { zoom: 1, lens: "main", ev: 0, aeLock: false, focus: { mode: "auto" }, ...over };
}

async function setup(opts: {
  camera?: CameraMode;
  caps?: AppState["stream"]["controlsCaps"];
  controls?: ControlsState | null;
}) {
  const setControl = vi.fn(async () => {});
  const setPreviewTapEnabled = vi.fn(async () => {});
  const api = {
    setControl,
    setPreviewTapEnabled,
    getCapabilities: async () => ({ caps: {} }),
    getKnownPcs: async () => ({ pcs: [] }),
    getPermissions: async () => ({ camera: "granted", mic: "granted", notifications: "granted" }),
    addListener: async () => ({ remove: async () => {} }),
  } as unknown as LocalCameraApi;
  const state: AppState = {
    ...initialState,
    stream: {
      ...initialState.stream,
      camera: opts.camera ?? "back",
      controlsCaps: opts.caps ?? { back: BACK, front: FRONT },
      controls: opts.controls === undefined ? ctl() : opts.controls,
    },
  };
  await renderWithProviders(
    <AppProvider initialState={state} localCamera={api}>
      <CameraControls />
    </AppProvider>,
  );
  return { setControl, setPreviewTapEnabled };
}

const openPanel = () => fireEvent.click(screen.getByRole("button", { name: /Exposi|Exposure/ }));

describe("CameraControls", () => {
  it("UT-10.08a: três marcas (0,5 / 1 / 3) com lentes da traseira", async () => {
    await setup({});
    const marks = screen.getAllByTestId("zoom-mark").map((m) => m.textContent);
    expect(marks).toHaveLength(3);
    expect(marks.join("|")).toMatch(/0[.,]5×\|1×\|3×/);
    const slider = screen.getByRole("slider", { name: /Zoom/ });
    expect(slider).toHaveAttribute("min", "0.5");
    expect(slider).toHaveAttribute("max", "3");
  });

  it("UT-10.08a: só a lente principal / frontal tem marcas 1 e 3", async () => {
    await setup({ camera: "front", controls: ctl() });
    const marks = screen.getAllByTestId("zoom-mark").map((m) => m.textContent);
    expect(marks.join("|")).toMatch(/^1×\|3×$/);
    expect(screen.getByRole("slider", { name: /Zoom/ })).toHaveAttribute("min", "1");
  });

  it("UT-10.08a: sem controls nada é renderizado", async () => {
    const { setPreviewTapEnabled } = await setup({ caps: {} });
    expect(screen.queryByRole("slider")).toBeNull();
    expect(screen.queryByRole("region")).toBeNull();
    expect(setPreviewTapEnabled).toHaveBeenLastCalledWith({ enabled: false });
  });

  it("slider de zoom e marca chamam setControl; o valor exibido vem do STATE", async () => {
    const { setControl } = await setup({ controls: ctl({ zoom: 1.5 }) });
    expect(screen.getByTestId("zoom-readout").textContent).toMatch(/1[.,]5×/);
    fireEvent.change(screen.getByRole("slider", { name: /Zoom/ }), { target: { value: "2" } });
    expect(setControl).toHaveBeenLastCalledWith({ key: "controls.zoom", value: 2 });
    fireEvent.click(screen.getAllByTestId("zoom-mark")[0]!);
    expect(setControl).toHaveBeenLastCalledWith({ key: "controls.zoom", value: 0.5 });
  });

  it("painel: EV, trava de exposição e foco enviam as chaves do protocolo", async () => {
    const { setControl, setPreviewTapEnabled } = await setup({});
    expect(setPreviewTapEnabled).toHaveBeenLastCalledWith({ enabled: true });
    openPanel();
    fireEvent.change(screen.getByRole("slider", { name: /Exposi|Exposure/ }), { target: { value: "0.5" } });
    expect(setControl).toHaveBeenLastCalledWith({ key: "controls.ev", value: 0.5 });
    fireEvent.click(screen.getByRole("button", { name: /Travar exposi|Lock exposure/ }));
    expect(setControl).toHaveBeenLastCalledWith({ key: "controls.aeLock", value: true });
    fireEvent.click(screen.getByRole("button", { name: /Travar foco|Lock focus/ }));
    expect(setControl).toHaveBeenLastCalledWith({ key: "controls.focus.mode", value: "locked" });
  });

  it("UT-10.08b: lente ultra-wide desabilita foco com o motivo e desliga o toque", async () => {
    const { setPreviewTapEnabled } = await setup({ controls: ctl({ lens: "ultrawide", zoom: 0.5 }) });
    expect(setPreviewTapEnabled).toHaveBeenLastCalledWith({ enabled: false });
    openPanel();
    expect(screen.getByRole("button", { name: /Travar foco|Lock focus/ })).toBeDisabled();
    expect(screen.getByRole("button", { name: /Autom/ })).toBeDisabled();
    expect(screen.getByRole("status").textContent).toMatch(/foco ajust|adjustable focus/);
  });

  it("UT-10.08b: câmera frontal (focus.tap=false) desabilita foco com o motivo", async () => {
    await setup({ camera: "front" });
    openPanel();
    expect(screen.getByRole("button", { name: /Travar foco|Lock focus/ })).toBeDisabled();
    expect(screen.getByRole("status")).toBeInTheDocument();
  });
});
