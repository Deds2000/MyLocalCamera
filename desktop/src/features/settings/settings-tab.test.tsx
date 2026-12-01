import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { act, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createAppStore } from "@/store";
import { SettingsTab } from "./SettingsTab";

const { invokeMock, openPathMock } = vi.hoisted(() => ({
  invokeMock: vi.fn(),
  openPathMock: vi.fn(),
}));

vi.mock("@tauri-apps/api/core", () => ({ invoke: invokeMock }));
vi.mock("@tauri-apps/plugin-opener", () => ({ openPath: openPathMock }));

describe("SettingsTab (F3-T14a2)", () => {
  beforeEach(() => {
    localStorage.clear();
    Object.defineProperty(HTMLElement.prototype, "hasPointerCapture", {
      configurable: true,
      value: () => false,
    });
    Object.defineProperty(HTMLElement.prototype, "setPointerCapture", {
      configurable: true,
      value: () => undefined,
    });
    Object.defineProperty(HTMLElement.prototype, "releasePointerCapture", {
      configurable: true,
      value: () => undefined,
    });
    Object.defineProperty(HTMLElement.prototype, "scrollIntoView", {
      configurable: true,
      value: () => undefined,
    });
    invokeMock.mockReset();
    invokeMock.mockImplementation((command: string) => {
      if (command === "get_log_level") return Promise.resolve("info");
      if (command === "prepare_log_directory") return Promise.resolve("C:/localcamera/logs");
      return Promise.resolve(undefined);
    });
    openPathMock.mockReset();
    openPathMock.mockResolvedValue(undefined);
  });

  it("altera idioma e nível de log usando as ações correspondentes", async () => {
    const user = userEvent.setup();
    const store = createAppStore();
    await renderWithProviders(<SettingsTab store={store} />);
    await act(async () => { await Promise.resolve(); });

    await waitFor(() => expect(screen.getByRole("combobox", { name: "Nível de log" })).toBeEnabled());
    await user.click(screen.getByRole("combobox", { name: "Idioma" }));
    await user.click(await screen.findByRole("option", { name: "English" }));
    expect(store.getState().settings.language).toBe("en");
    await waitFor(() => expect(screen.getByRole("heading", { name: "Settings" })).toBeInTheDocument());

    await user.click(screen.getByRole("combobox", { name: "Log level" }));
    const debugOption = await screen.findByRole("option", { name: "Debug" });
    await act(async () => {
      await user.click(debugOption);
      await Promise.resolve();
    });
    await waitFor(() => expect(invokeMock).toHaveBeenCalledWith("set_log_level", { level: "debug" }));
  });

  it("mostra o nível efetivo recebido do backend ao abrir Ajustes", async () => {
    invokeMock.mockImplementation((command: string) =>
      Promise.resolve(command === "get_log_level" ? "debug" : undefined),
    );
    await renderWithProviders(<SettingsTab store={createAppStore()} />);
    await act(async () => { await Promise.resolve(); });

    await waitFor(() => expect(screen.getByRole("combobox", { name: "Nível de log" })).toHaveTextContent("Depuração"));
    expect(invokeMock).toHaveBeenCalledWith("get_log_level");
  });

  it("prepara e abre a pasta de logs", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<SettingsTab store={createAppStore()} />);
    await act(async () => { await Promise.resolve(); });

    await user.click(screen.getByRole("button", { name: "Abrir pasta de logs" }));
    await waitFor(() => expect(invokeMock).toHaveBeenCalledWith("prepare_log_directory"));
    expect(openPathMock).toHaveBeenCalledWith("C:/localcamera/logs");
  });

  it("mantém ações futuras desabilitadas e anuncia o motivo", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<SettingsTab store={createAppStore()} />);
    await act(async () => { await Promise.resolve(); });

    expect(screen.getByRole("button", { name: "Exportar diagnóstico" })).toBeDisabled();
    const exportGroup = screen.getByRole("group", {
      name: "Exportar diagnóstico. Em breve: após a instrumentação da Fase 3 (F3-T17).",
    });
    await user.hover(exportGroup);
    expect(await screen.findByRole("tooltip")).toHaveTextContent("F3-T17");
    await waitFor(() => expect(screen.getByRole("status", { name: "Porta" })).toHaveTextContent("48650"));
  });
});
