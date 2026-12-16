import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { act, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createTauriClient } from "@/lib/tauri";
import { createAppStore } from "@/store";
import { SettingsTab } from "./SettingsTab";

const { invokeMock, openPathMock, openDialogMock } = vi.hoisted(() => ({
  invokeMock: vi.fn(),
  openPathMock: vi.fn(),
  openDialogMock: vi.fn(),
}));

vi.mock("@tauri-apps/api/core", () => ({ invoke: invokeMock }));
vi.mock("@tauri-apps/plugin-opener", () => ({ openPath: openPathMock }));
vi.mock("@tauri-apps/plugin-dialog", () => ({ open: openDialogMock }));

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

  it("exporta o diagnóstico e anuncia o caminho gerado", async () => {
    const user = userEvent.setup();
    invokeMock.mockImplementation((command: string) => {
      if (command === "get_log_level") return Promise.resolve("info");
      if (command === "get_preview_draw_stats") {
        return Promise.resolve({
          fps: null,
          interval: null,
          samples: 0,
          receiveToCanvas: null,
          correlatedSamples: 0,
          clockUncertaintyUs: null,
        });
      }
      if (command === "export_perf_report") return Promise.resolve("C:/docs/perf/fase-3.md");
      return Promise.resolve(undefined);
    });
    await renderWithProviders(<SettingsTab store={createAppStore()} />);
    await act(async () => { await Promise.resolve(); });

    await user.click(screen.getByRole("button", { name: "Exportar diagnóstico" }));
    await waitFor(() => expect(invokeMock).toHaveBeenCalledWith("get_preview_draw_stats", {
      timestamps: [],
      receiveToCanvasUs: [],
      clockUncertaintyUs: [],
    }));
    await waitFor(() => expect(invokeMock).toHaveBeenCalledWith("export_perf_report", {
      drawStats: {
        fps: null,
        interval: null,
        samples: 0,
        receiveToCanvas: null,
        correlatedSamples: 0,
        clockUncertaintyUs: null,
      },
      camera: {
        rev: null, active: null, width: null, height: null, fps: null,
        bitrateKbps: null, bitrateAuto: null, rejections: [], bitrateHistoryKbps: [],
      },
    }));
    const exportArgs = invokeMock.mock.calls.find(([name]) => name === "export_perf_report")?.[1];
    expect(JSON.stringify(exportArgs)).not.toMatch(/deviceId|"ip"/);
    expect(await screen.findByText("Relatório salvo em C:/docs/perf/fase-3.md.")).toBeInTheDocument();
    await waitFor(() => expect(screen.getByRole("status", { name: "Porta" })).toHaveTextContent("48650"));
  });

  it("anuncia uma falha na exportação do diagnóstico", async () => {
    const user = userEvent.setup();
    invokeMock.mockImplementation((command: string) => {
      if (command === "get_log_level") return Promise.resolve("info");
      if (command === "get_preview_draw_stats") return Promise.resolve({});
      if (command === "export_perf_report") return Promise.reject(new Error("export failed"));
      return Promise.resolve(undefined);
    });
    await renderWithProviders(<SettingsTab store={createAppStore()} />);
    await act(async () => { await Promise.resolve(); });

    await user.click(screen.getByRole("button", { name: "Exportar diagnóstico" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("Não foi possível exportar");
  });
});

describe("SettingsTab — caminho do ADB (F5-T01)", () => {
  beforeEach(() => {
    localStorage.clear();
    invokeMock.mockReset();
    openDialogMock.mockReset();
    openPathMock.mockReset();
  });

  function adbStore(status: (path: string | null) => unknown) {
    invokeMock.mockImplementation((command: string, args?: { path?: string | null }) => {
      if (command === "get_log_level") return Promise.resolve("info");
      if (command === "set_adb_path") return Promise.resolve(status(args?.path ?? null));
      return Promise.resolve(undefined);
    });
    const client = createTauriClient({
      invoke: <T,>(command: string, args?: Record<string, unknown>) =>
        invokeMock(command, args) as Promise<T>,
      listen: async () => () => undefined,
    });
    return createAppStore(client);
  }

  const found = { state: "found", source: "config", version: "37.0.1" } as const;

  it("valida o caminho digitado, persiste no localStorage e reenvia ao backend", async () => {
    const user = userEvent.setup();
    const store = adbStore(() => found);
    await renderWithProviders(<SettingsTab store={store} />);
    await act(async () => { await Promise.resolve(); });

    const input = screen.getByRole("textbox", { name: "Caminho do ADB" });
    expect(input).toBeEnabled();
    await user.type(input, "C:\\sdk\\adb.exe");
    await user.keyboard("{Enter}");

    await waitFor(() =>
      expect(invokeMock).toHaveBeenCalledWith("set_adb_path", { path: "C:\\sdk\\adb.exe" }),
    );
    expect(store.getState().settings.adbPath).toBe("C:\\sdk\\adb.exe");
    expect(localStorage.getItem("adb-path")).toBe("C:\\sdk\\adb.exe");
    expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });

  it("mostra erro por chave i18n quando o backend diz que o caminho é inválido", async () => {
    const user = userEvent.setup();
    const store = adbStore(() => ({ state: "adb_config_invalid" }));
    await renderWithProviders(<SettingsTab store={store} />);
    await act(async () => { await Promise.resolve(); });

    await user.type(screen.getByRole("textbox", { name: "Caminho do ADB" }), "errado.exe");
    await user.keyboard("{Enter}");

    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Caminho do ADB inválido: o arquivo não existe ou não respondeu.",
    );
  });

  it("Limpar envia null ao backend e esvazia o campo", async () => {
    const user = userEvent.setup();
    const store = adbStore(() => found);
    await renderWithProviders(<SettingsTab store={store} />);
    await act(async () => { await Promise.resolve(); });

    await user.click(screen.getByRole("button", { name: "Limpar" }));

    await waitFor(() => expect(invokeMock).toHaveBeenCalledWith("set_adb_path", { path: null }));
    expect(screen.getByRole("textbox", { name: "Caminho do ADB" })).toHaveValue("");
    expect(store.getState().settings.adbPath).toBeNull();
  });

  it("Procurar usa o diálogo de arquivos e aplica o caminho escolhido", async () => {
    const user = userEvent.setup();
    const store = adbStore(() => found);
    openDialogMock.mockResolvedValue("C:\\escolhido\\adb.exe");
    await renderWithProviders(<SettingsTab store={store} />);
    await act(async () => { await Promise.resolve(); });

    await user.click(screen.getByRole("button", { name: "Procurar…" }));

    await waitFor(() =>
      expect(invokeMock).toHaveBeenCalledWith("set_adb_path", { path: "C:\\escolhido\\adb.exe" }),
    );
    expect(screen.getByRole("textbox", { name: "Caminho do ADB" })).toHaveValue("C:\\escolhido\\adb.exe");
  });
});
