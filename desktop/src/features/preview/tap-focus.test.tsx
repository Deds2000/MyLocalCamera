// F10-T11: UT-10.08e — clique na prévia vira `controls.focus.tap` no quadro codificado.
import { act, fireEvent, render, screen } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { createAppStore } from "@/store";
import type { CameraCapsInfo, ConnectionEvent, PreviewGeometry, TauriClient } from "@/lib/tauri";
import { clickToGeometry, useTapFocus } from "./useTapFocus";

const connected = (): ConnectionEvent => ({
  state: "streaming", sessionId: null, deviceId: null, name: null, model: null,
  transport: null, ip: null, errorCode: null, requestedPort: null, effectivePort: null,
});
const controls: NonNullable<CameraCapsInfo["controls"]> = {
  zoom: { min: 0.5, max: 3, step: 0.05, lenses: [] },
  focus: { tap: true, lock: true, noFocusLenses: ["ultrawide"] },
};

function makeStore(lens = "main") {
  const store = createAppStore();
  store.getState().applyConnectionEvent(connected());
  store.getState().applyCameraState({
    rev: 1,
    camera: { mode: "single", active: "back" },
    video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8000 },
    presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
    audio: { enabled: false, gain: 1 },
    controls: { zoom: 1, lens, ev: 0, aeLock: false, focus: { mode: "auto" } },
  });
  store.getState().setCameraCaps([{ facing: "back", modes: [], controls }]);
  return store;
}

function Harness({ store, client }: { store: ReturnType<typeof createAppStore>; client: TauriClient }) {
  const tap = useTapFocus(store, client);
  return (
    <div data-testid="host">
      <canvas data-testid="surface" onClick={(e) => void tap.onTap(e)} />
      {tap.ring ? <span data-testid="focus-ring" /> : null}
    </div>
  );
}

function clientFor(geometry: PreviewGeometry | null) {
  const invoke = vi.fn(async (command: string) => (command === "get_preview_geometry" ? geometry : undefined));
  return { client: { invoke } as unknown as TauriClient, invoke };
}

function clickAt(x: number, y: number, size = { w: 960, h: 540 }) {
  const surface = screen.getByTestId("surface");
  const rect = { left: 0, top: 0, width: size.w, height: size.h, right: size.w, bottom: size.h, x: 0, y: 0 };
  surface.getBoundingClientRect = () => rect as DOMRect;
  screen.getByTestId("host").getBoundingClientRect = () => rect as DOMRect;
  return act(async () => { fireEvent.click(surface, { clientX: x, clientY: y }); });
}

describe("toque na prévia (F10-T11)", () => {
  // Quadro 1920x1080, giro total 90, espelho, contain: valor dourado (mesma tabela do UT-10.07).
  const geometry: PreviewGeometry = { frameWidth: 1920, frameHeight: 1080, rotationTotal: 90, mirror: true, cover: false };

  it("UT-10.08e: rotação 90 + espelho envia o ponto esperado e mostra o anel", async () => {
    const { client, invoke } = clientFor(geometry);
    render(<Harness store={makeStore()} client={client} />);
    // Canvas 1920x1080 mostra o quadro girado (1080x1920) em 607,5 x 1080 centrado em x=656,25.
    // Ponto no canvas (808,125 ; 810) = u 0,25 / v 0,75; espelho -> u 0,75; giro 90 -> (v, 1-u).
    await clickAt(808.125 / 2, 810 / 2);
    expect(invoke).toHaveBeenCalledWith("send_camera_set", { items: [{ key: "controls.focus.tap", value: "0.7500,0.2500" }] });
    expect(screen.getByTestId("focus-ring")).toBeInTheDocument();
  });

  it("elemento fora de 16:9 é esticado sobre o canvas (sem barras)", () => {
    const mapped = clickToGeometry({ width: 500, height: 500 }, 250, 125, geometry)!;
    expect(mapped.px).toBeCloseTo(960);
    expect(mapped.py).toBeCloseTo(270);
  });

  it("clique nas barras do contain (fora da imagem) é ignorado", async () => {
    const { client, invoke } = clientFor(geometry);
    render(<Harness store={makeStore()} client={client} />);
    await clickAt(10, 270);
    expect(invoke).not.toHaveBeenCalledWith("send_camera_set", expect.anything());
  });

  it("lente sem foco, sem quadro ou sem controles: nada é enviado", async () => {
    const a = clientFor(geometry);
    const view = render(<Harness store={makeStore("ultrawide")} client={a.client} />);
    await clickAt(480, 270);
    expect(a.invoke).not.toHaveBeenCalled();
    view.unmount();
    const b = clientFor(null);
    render(<Harness store={makeStore()} client={b.client} />);
    await clickAt(480, 270);
    expect(b.invoke).not.toHaveBeenCalledWith("send_camera_set", expect.anything());
  });
});
