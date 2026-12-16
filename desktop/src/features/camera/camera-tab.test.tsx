import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createAppStore } from "@/store";
import type { ConnectionEvent } from "@/lib/tauri";
import { CameraTab } from "./CameraTab";

const setCameraValuesMock = vi.hoisted(() => vi.fn().mockResolvedValue(true));
vi.mock("@/features/camera/camera-api", () => ({ setCameraValues: setCameraValuesMock }));

const streaming = (): ConnectionEvent => ({
  state: "streaming",
  sessionId: null, deviceId: null, name: null, model: null,
  transport: null, ip: null, errorCode: null,
  requestedPort: null, effectivePort: null,
});

describe("CameraTab (F3-T14a2)", () => {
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
    expect(screen.getAllByText("Aplicado no PC")).toHaveLength(2);
  });

  it("desabilita controles remotos e explica a fase ao focar", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<CameraTab store={createAppStore()} />);

    const source = screen.getByRole("group", { name: "Câmera. Disponível na fase 6." });
    expect(screen.getByRole("combobox", { name: "Câmera" })).toBeDisabled();
    await user.hover(source);
    expect(await screen.findByRole("tooltip")).toHaveTextContent("Disponível na fase 6.");
  });
});
