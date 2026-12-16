import { renderWithProviders } from "@localcamera/shared/test";
import { act, screen } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createAppStore } from "@/store";
import { createMockTauriAdapter, createTauriClient } from "@/lib/tauri";
import type { CameraStateEvent } from "@/store/camera-reconcile";
import { AudioTab } from "./AudioTab";

const state = (enabled: boolean): CameraStateEvent => ({
  rev: 1,
  camera: { mode: "single", active: "back" },
  video: { width: 1920, height: 1080, fps: 30, bitrateKbps: 8000 },
  presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
  audio: { enabled, gain: 1 },
});

const setCameraValuesMock = vi.hoisted(() => vi.fn().mockResolvedValue(true));
vi.mock("@/features/camera/camera-api", () => ({ setCameraValues: setCameraValuesMock }));

function setup() {
  const adapter = createMockTauriAdapter();
  const invoke = vi.fn(async (command: string) => (
    command === "audio_get_state"
      ? { state: "idle", gain: 1, delayMs: 0, cablePresent: false }
      : undefined
  ));
  const client = createTauriClient({ ...adapter, invoke: invoke as typeof adapter.invoke });
  const store = createAppStore(client);
  return { store };
}

describe("AudioTab (F8-T07)", () => {
  beforeEach(() => localStorage.clear());

  it("sem sessão: interruptor desabilitado e aviso do VB-CABLE ausente", async () => {
    const { store } = setup();
    await renderWithProviders(<AudioTab store={store} />);
    expect(screen.getByRole("switch", { name: "Microfone do celular" })).toBeDisabled();
    expect(await screen.findByText("VB-CABLE não instalado", { selector: "p.font-semibold" })).toBeInTheDocument();
    expect(screen.getByTestId("audio-cable-status")).toHaveAttribute("data-status", "missing");
  });

  it("reflete o STATE e envia SET audio.enabled", async () => {
    const user = userEvent.setup();
    const { store } = setup();
    act(() => {
      store.setState({ connection: { ...store.getState().connection, state: "connected" } });
      store.getState().applyCameraState(state(true));
    });
    await renderWithProviders(<AudioTab store={store} />);
    const toggle = screen.getByRole("switch", { name: "Microfone do celular" });
    expect(toggle).toBeChecked();
    await user.click(toggle);
    expect(setCameraValuesMock).toHaveBeenCalledWith([{ key: "audio.enabled", value: false }], store);
  });
});
