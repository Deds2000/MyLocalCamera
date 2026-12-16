import { act, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { renderWithProviders } from "@localcamera/shared/test";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createMockTauriAdapter, createTauriClient, type HealthInfo } from "@/lib/tauri";
import { createAppStore } from "@/store";
import { HealthBar } from "./HealthBar";

const info = (
  state: HealthInfo["server"]["state"],
  discovery: HealthInfo["discovery"] = { state: "active", reason: null },
): HealthInfo => ({
  server: { state, port: 48650, effectivePort: state === "altPort" ? 48651 : 48650 },
  discovery,
  stubs: ["em breve"],
});

function renderHealth(state: HealthInfo["server"]["state"] | null = "listening") {
  const adapter = createMockTauriAdapter();
  const store = createAppStore(createTauriClient(adapter));
  if (state)
    act(() =>
      store.setState({
        health: { data: info(state), loading: false, errorCode: null, restarting: false },
      }),
    );
  return { store, adapter, render: renderWithProviders(<HealthBar store={store} />) };
}

describe("HealthBar", () => {
  beforeEach(() => {
    localStorage.clear();
  });
  it.each([
    ["listening", "Servidor :48650", "Servidor :48650"],
    ["altPort", ":48651 (porta alterada)", "Servidor :48651 (porta alterada)"],
    ["failed", "Servidor parado", "Servidor parado"],
  ] as const)("renderiza servidor %s", async (state, text, accessibleName) => {
    await renderHealth(state).render;
    expect(screen.getByText(text)).toBeInTheDocument();
    expect(screen.getByRole("button", { name: accessibleName })).toBeInTheDocument();
  });
  it("exibe o indicador Áudio (F8-T07) e o indicador Descoberta real (F5-T06)", async () => {
    await renderHealth().render;
    expect(screen.getByText("Áudio desligado")).toBeInTheDocument();
    expect(screen.getByText("Visível na rede")).toBeInTheDocument();
    expect(document.querySelector('[data-kind="discovery"]')).toBeInTheDocument();
    expect(document.querySelector('[data-kind="audio"]')).not.toHaveProperty("tagName", "BUTTON");
    expect(document.querySelector('[data-kind="adb"]')).toHaveProperty("tagName", "BUTTON");
  });
  it("mostra Descoberta indisponível quando o anúncio está parado (F5-T06)", async () => {
    const store = createAppStore(createTauriClient(createMockTauriAdapter()));
    act(() =>
      store.setState({
        health: {
          data: info("listening", { state: "unavailable", reason: "server_down" }),
          loading: false,
          errorCode: null,
          restarting: false,
        },
      }),
    );
    await renderWithProviders(<HealthBar store={store} />);
    expect(await screen.findByText("Descoberta indisponível")).toBeInTheDocument();
  });
  it("mostra o ADB ausente no rodapé e abre Ajustes ao clicar (mock sem adb)", async () => {
    const user = userEvent.setup();
    const { store } = renderHealth();
    expect(await screen.findByText("ADB ausente")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "ADB" }));
    expect(store.getState().ui.activeTab).toBe("settings");
  });
  it("mostra a versão do ADB encontrado no rodapé", async () => {
    const adapter = createMockTauriAdapter();
    const client = createTauriClient({
      ...adapter,
      invoke: async <T,>(command: string, args?: Record<string, unknown>) =>
        (command === "set_adb_path" || command === "adb_status"
          ? { state: "found", source: "config", version: "37.0.1" }
          : adapter.invoke<T>(command, args)) as T,
    });
    const store = createAppStore(client);
    await renderWithProviders(<HealthBar store={store} client={client} />);
    expect(await screen.findByText("ADB v37.0.1")).toBeInTheDocument();
  });
  it("renderiza o indicador da câmera virtual com cliente injetado", async () => {
    const adapter = createMockTauriAdapter();
    const client = createTauriClient({
      ...adapter,
      invoke: async <T,>(command: string) =>
        (command === "vcam_state"
          ? { state: "in_use", errorCode: null, consumers: 1 }
          : adapter.invoke(command)) as T,
    });
    const store = createAppStore(client);
    act(() =>
      store.setState({
        health: { data: info("listening"), loading: false, errorCode: null, restarting: false },
      }),
    );
    await renderWithProviders(<HealthBar store={store} client={client} />);
    expect(await screen.findByText("Câmera em uso (1)")).toBeInTheDocument();
    expect(screen.getByTestId("vcam-indicator")).toHaveAccessibleName("Câmera virtual: Câmera em uso (1)");
  });
  it("abre detalhe de escuta e fecha com Escape devolvendo foco", async () => {
    const user = userEvent.setup();
    await renderHealth().render;
    const trigger = screen.getByRole("button", { name: /^Servidor/ });
    await user.click(trigger);
    expect(screen.getByRole("dialog", { name: "Detalhes do servidor" })).toHaveTextContent(
      "porta 48650",
    );
    await user.keyboard("{Escape}");
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(trigger).toHaveFocus();
  });
  it("fecha ao clicar fora e devolve foco ao botão Servidor", async () => {
    const user = userEvent.setup();
    await renderHealth().render;
    const trigger = screen.getByRole("button", { name: /^Servidor/ });
    await user.click(trigger);
    expect(screen.getByRole("dialog")).toBeInTheDocument();
    await user.click(document.body);
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(trigger).toHaveFocus();
  });
  it("mostra ajustes desabilitados e tooltip no estado de porta alternativa", async () => {
    const user = userEvent.setup();
    await renderHealth("altPort").render;
    await user.click(screen.getByRole("button", { name: /^Servidor/ }));
    expect(screen.getByRole("button", { name: "Abrir Ajustes" })).toBeDisabled();
    await user.hover(screen.getByText("Abrir Ajustes").parentElement!);
    expect(await screen.findByText("Os Ajustes estarão disponíveis em breve.")).toBeInTheDocument();
  });
  it("aciona retry e apresenta progresso e falha sem inventar estado", async () => {
    const user = userEvent.setup();
    const adapter = createMockTauriAdapter();
    const store = createAppStore(createTauriClient(adapter));
    act(() =>
      store.setState({
        health: { data: info("failed"), loading: false, errorCode: null, restarting: false },
      }),
    );
    let finishRestart!: () => void;
    const restart = vi.fn(async () => {
      store.setState((state) => ({ health: { ...state.health, restarting: true } }));
      await new Promise<void>((resolve) => {
        finishRestart = resolve;
      });
      store.setState((state) => ({
        health: { ...state.health, restarting: false, errorCode: "HEALTH_RESTART_FAILED" },
      }));
    });
    store.setState({ restartServer: restart });
    await renderWithProviders(<HealthBar store={store} />);
    await user.click(screen.getByRole("button", { name: /^Servidor/ }));
    await user.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(restart).toHaveBeenCalledOnce();
    expect(await screen.findByRole("button", { name: "Reiniciando…" })).toBeDisabled();
    await act(async () => {
      finishRestart();
    });
    expect(await screen.findByRole("status")).toHaveTextContent("Não foi possível reiniciar");
  });
  it("recarrega health em vez de reiniciar quando ainda não há dados", async () => {
    const user = userEvent.setup();
    const adapter = createMockTauriAdapter();
    const store = createAppStore(createTauriClient(adapter));
    const loadHealth = vi.fn(async () => {});
    const restart = vi.fn(async () => {});
    store.setState({
      health: { data: null, loading: true, errorCode: null, restarting: false },
      loadHealth,
      restartServer: restart,
    });
    await renderWithProviders(<HealthBar store={store} />);
    await user.click(screen.getByRole("button", { name: /^Servidor/ }));
    await user.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(loadHealth).toHaveBeenCalledOnce();
    expect(restart).not.toHaveBeenCalled();
  });

  it("mantém rodapé de 32px e popover visível fora dos limites da barra", async () => {
    await renderHealth().render;
    const bar = screen.getByTestId("health-bar");
    expect(bar).toHaveClass("h-8", "min-w-0");
    expect(bar).not.toHaveClass("overflow-hidden");
    expect(bar.querySelectorAll("[data-kind]")).toHaveLength(5);
    const shellFooter = document.createElement("footer");
    shellFooter.className = "h-8 shrink-0 border-t border-glass-border bg-raised";
    expect(shellFooter).not.toHaveClass("overflow-hidden");
    await userEvent.setup().click(screen.getByRole("button", { name: /^Servidor/ }));
    const popover = screen.getByTestId("health-popover");
    expect(popover.parentElement).toBe(bar.querySelector(".relative"));
    expect(popover).toHaveClass("absolute", "bottom-full");
  });
});
