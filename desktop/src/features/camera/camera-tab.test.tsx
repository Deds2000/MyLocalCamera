import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { act, fireEvent, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createAppStore } from "@/store";
import type { ConnectionEvent } from "@/lib/tauri";
import type { CameraStateEvent } from "@/store/camera-reconcile";
import { CameraTab } from "./CameraTab";

const setCameraValuesMock = vi.hoisted(() => vi.fn().mockResolvedValue(true));
vi.mock("@/features/camera/camera-api", () => ({ setCameraValues: setCameraValuesMock }));

const streaming = (): ConnectionEvent => ({
  state: "streaming",
  sessionId: null, deviceId: null, name: null, model: null,
  transport: null, ip: null, errorCode: null,
  requestedPort: null, effectivePort: null,
});

const backCaps = (): ConnectionEvent["caps"] => ({
  cameras: [
    { facing: "back", modes: [{ w: 1920, h: 1080, fps: [30] }, { w: 1280, h: 720, fps: [30] }] },
  ],
});

function videoState(overrides: Partial<CameraStateEvent["video"]> = {}): CameraStateEvent {
  return {
    rev: 1,
    camera: { mode: "single", active: "back" },
    video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8000, bitrateAuto: false, ...overrides },
    presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
    audio: { enabled: false, gain: 1 },
  };
}

/** Sessão conectada com STATE e caps: o cenário base dos casos de controle. */
function connectedStore(overrides: Partial<CameraStateEvent["video"]> = {}) {
  const store = createAppStore();
  store.getState().applyConnectionEvent(streaming());
  store.getState().applyCameraState(videoState(overrides));
  store.getState().setCameraCaps(backCaps()?.cameras ?? []);
  return store;
}

describe("CameraTab (F3-T14a2; F6-T05)", () => {
  beforeEach(() => {
    localStorage.clear();
    setCameraValuesMock.mockClear();
  });

  it("envia SET de espelho/rotação por câmera quando conectado", async () => {
    const user = userEvent.setup();
    const store = createAppStore();
    store.getState().applyConnectionEvent(streaming());
    await renderWithProviders(<CameraTab store={store} />);

    await user.click(screen.getByRole("switch", { name: "Espelhar" }));
    await user.click(screen.getByRole("radio", { name: "90°" }));

    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "presentation.mirror.back", value: true }], store);
    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "presentation.rotation.back", value: 90 }], store);
    // Espelho, rotação e ajuste da saída rodam no PC.
    expect(screen.getAllByText("Aplicado no PC")).toHaveLength(3);
  });

  // UT-6.14 (F6-T05): os sete casos dos controles remotos.

  it("1. sem sessão, o Select de resolução está desabilitado", async () => {
    await renderWithProviders(<CameraTab store={createAppStore()} />);

    expect(screen.getByRole("combobox", { name: "Resolução" })).toBeDisabled();
    expect(screen.getByRole("combobox", { name: "Taxa de quadros" })).toBeDisabled();
    expect(screen.getByRole("switch", { name: "Bitrate automático" })).toBeDisabled();
  });

  it("2. com sessão e caps, as opções de resolução são 1080p e 720p, nessa ordem", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<CameraTab store={connectedStore()} />);

    await user.click(screen.getByRole("combobox", { name: "Resolução" }));
    const labels = screen.getAllByRole("option").map((option) => option.textContent?.trim());
    expect(labels).toEqual(["1080p", "720p"]);
  });

  it("3. escolher 720p chama send_camera_set uma vez, com width e height no mesmo array", async () => {
    const user = userEvent.setup();
    const store = connectedStore();
    await renderWithProviders(<CameraTab store={store} />);

    await user.click(screen.getByRole("combobox", { name: "Resolução" }));
    await user.click(screen.getByRole("option", { name: "720p" }));

    // O fps atual (30) existe em 720p, então o lote é só width+height.
    expect(setCameraValuesMock).toHaveBeenCalledTimes(1);
    expect(setCameraValuesMock).toHaveBeenCalledWith(
      [{ key: "video.width", value: 1280 }, { key: "video.height", value: 720 }], store);
  });

  it("4. com bitrate automático ligado, o slider está desabilitado", async () => {
    await renderWithProviders(<CameraTab store={connectedStore({ bitrateAuto: true })} />);

    // O thumb do Radix é um span (role="slider"); o estado desabilitado é
    // exposto por aria-disabled (toBeDisabled do jest-dom só vale para tags
    // de formulário). O motivo fica no rótulo do grupo (tooltip no hover).
    expect(screen.getByRole("slider", { name: "Bitrate" })).toHaveAttribute("aria-disabled", "true");
    expect(
      screen.getByRole("group", { name: "Bitrate. Desligue o bitrate automático para ajustar." }),
    ).toBeInTheDocument();
  });

  it("5. com pendente em camera.active, mostra Aplicando…", async () => {
    const store = connectedStore();
    store.getState().markCameraPending([{ key: "camera.active", value: "front" }], Date.now());
    await renderWithProviders(<CameraTab store={store} />);

    expect(screen.getByText("Aplicando…")).toBeInTheDocument();
  });

  it("6. o slider agrupa mudanças e envia uma única chamada após o debounce", async () => {
    const store = connectedStore();
    await renderWithProviders(<CameraTab store={store} />);

    vi.useFakeTimers();
    try {
      const slider = screen.getByRole("slider", { name: "Bitrate" });
      // 10 mudanças em ~200 ms (a cada ArrowRight, +0,5 Mbps sobre 8,0).
      for (let i = 0; i < 10; i++) fireEvent.keyDown(slider, { key: "ArrowRight" });
      expect(setCameraValuesMock).not.toHaveBeenCalled();

      act(() => { vi.advanceTimersByTime(300); });
      expect(setCameraValuesMock).toHaveBeenCalledTimes(1);
      expect(setCameraValuesMock).toHaveBeenCalledWith(
        [{ key: "video.bitrateKbps", value: 13000 }], store);
    } finally {
      vi.useRealTimers();
    }
  });

  it("7. a opção Dupla não existe", async () => {
    await renderWithProviders(<CameraTab store={createAppStore()} />);

    expect(screen.queryByRole("radio", { name: /dupla|duas câmeras/i })).toBeNull();
    expect(screen.queryByText(/PiP|miniatura|fase 7/i)).toBeNull();
  });
});