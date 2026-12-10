import { act, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { renderWithProviders } from "@localcamera/shared/test";
import { buildPairingUri } from "@localcamera/shared/protocol";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { ConnectionInfo, TauriAdapter } from "@/lib/tauri";
import { createMockTauriAdapter, createTauriClient } from "@/lib/tauri";
import { createAppStore } from "@/store";
import { ConnectionTab } from "./ConnectionTab";

describe("ConnectionTab (F3-T04)", () => {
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
  });

  it("UT-3.23 só regenera o QR após confirmar; cancelar não altera nada", async () => {
    const user = userEvent.setup();
    const fixture = pairingClient();
    const store = createAppStore(fixture.client);
    // Fora do estado vazio (ex.: erro) o QR fica no painel; no estado vazio ele fica só no preview.
    store.getState().setConnectionError("connection_lost");
    const { container } = await renderWithProviders(<ConnectionTab store={store} />);
    const qr = () => container.querySelector('[data-testid="qr-card"] svg')?.outerHTML;

    await act(async () => { await waitFor(() => expect(qr()).toBeTruthy()); });
    await act(async () => { await Promise.resolve(); });
    const initialQr = qr();
    expect(screen.getByTestId("pairing-code")).toHaveTextContent("0123••••");

    await user.click(screen.getByTestId("regenerate-qr"));
    expect(await screen.findByTestId("regenerate-dialog")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Cancelar" }));
    await waitFor(() => expect(screen.queryByTestId("regenerate-dialog")).not.toBeInTheDocument());
    expect(fixture.regenerateCount()).toBe(0);
    expect(qr()).toBe(initialQr);

    await user.click(screen.getByTestId("regenerate-qr"));
    await user.click(await screen.findByRole("button", { name: "Confirmar" }));
    await waitFor(() => expect(qr()).not.toBe(initialQr));
    expect(fixture.regenerateCount()).toBe(1);
  });

  it("selecionar interface atualiza QR, usa porta efetiva e persiste a escolha", async () => {
    const user = userEvent.setup();
    const fixture = pairingClient({ effectivePort: 50123 });
    const store = createAppStore(fixture.client);
    store.getState().setConnectionError("connection_lost");
    const { container } = await renderWithProviders(<ConnectionTab store={store} />);
    const qr = () => container.querySelector('[data-testid="qr-card"] svg')?.outerHTML;

    await act(async () => { await waitFor(() => expect(qr()).toBeTruthy()); });
    await act(async () => { await Promise.resolve(); });
    const allNetworksQr = qr();
    await user.click(screen.getByTestId("interface-select"));
    await user.click(await screen.findByRole("option", { name: "Wi-Fi · 10.0.0.7" }));

    await act(async () => { await waitFor(() => expect(qr()).not.toBe(allNetworksQr)); });
    expect(screen.getByTestId("network-caption")).toHaveTextContent("10.0.0.7");
    expect(screen.getByTestId("network-caption")).toHaveTextContent("50123");
    expect(store.getState().settings.networkInterface).toBe("10.0.0.7");
  });

  it("no estado vazio o painel não repete o QR (já visível no preview), mas mantém o código", async () => {
    const fixture = pairingClient();
    const store = createAppStore(fixture.client);
    const { container } = await renderWithProviders(<ConnectionTab store={store} />);
    await waitFor(() => expect(screen.getByTestId("pairing-code")).toBeInTheDocument());
    expect(store.getState().connection.state).toBe("waiting");
    expect(container.querySelector('[data-testid="qr-card"]')).toBeNull();
  });

  it("mantém o código mascarado até a ação e copia apenas após pedido explícito", async () => {
    const user = userEvent.setup();
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", {
      configurable: true,
      value: { writeText },
    });
    const fixture = pairingClient();
    const store = createAppStore(fixture.client);
    await renderWithProviders(<ConnectionTab store={store} />);

    await screen.findByTestId("pairing-code");
    expect(screen.getByTestId("pairing-code")).toHaveTextContent("0123••••");
    await user.click(screen.getByRole("button", { name: "Mostrar código de pareamento" }));
    expect(screen.getByTestId("pairing-code")).toHaveTextContent("0123456789abcdef0123456789abcdef");
    await user.click(screen.getByRole("button", { name: "Copiar" }));
    await waitFor(() => expect(writeText).toHaveBeenCalledWith("0123456789abcdef0123456789abcdef"));
  });

  it("F5-T01: sem adb mostra o cartão explicativo e nenhum botão de download", async () => {
    const store = createAppStore(); // mock adapter: adb ausente
    await renderWithProviders(<ConnectionTab store={store} />);
    expect(await screen.findByTestId("adb-missing-card")).toHaveTextContent(
      "O ADB (Android Debug Bridge) não foi encontrado.",
    );
    expect(screen.queryByRole("button", { name: /Baixar|platform-tools/i })).toBeNull();
  });

  it("F5-T01: com adb encontrado a seção USB fica no estado vazio normal", async () => {
    const mock = createMockTauriAdapter();
    const client = createTauriClient({
      ...mock,
      invoke: async <T,>(command: string, args?: Record<string, unknown>) =>
        (command === "set_adb_path" || command === "adb_status"
          ? { state: "found", source: "path", version: "37.0.1" }
          : mock.invoke<T>(command, args)) as T,
    });
    const store = createAppStore(client);
    await renderWithProviders(<ConnectionTab store={store} />);
    expect(await screen.findByTestId("usb-empty-card")).toBeInTheDocument();
    expect(screen.queryByTestId("adb-missing-card")).toBeNull();
  });
});

function pairingClient(options: { effectivePort?: number } = {}) {
  let token = "0123456789abcdef0123456789abcdef";
  let regenerateCalls = 0;
  const getInfo = (): ConnectionInfo => ({
    port: 48650,
    effectivePort: options.effectivePort ?? 48650,
    interfaces: [
      { name: "Ethernet", ip: "192.168.1.20", isVirtual: false },
      { name: "Wi-Fi", ip: "10.0.0.7", isVirtual: false },
      { name: "Hyper-V", ip: "172.22.0.1", isVirtual: true },
    ],
    qrcodeUri: buildPairingUri({
      v: 1,
      hosts: ["192.168.1.20", "10.0.0.7"],
      port: options.effectivePort ?? 48650,
      token,
      pc: "localcamera-pc",
      name: "LocalCamera PC",
    }),
    pairCodeMasked: `${token.slice(0, 4)}••••`,
    pcId: "localcamera-pc",
    name: "LocalCamera PC",
  });
  const adapter: TauriAdapter = {
    async invoke<T>(command: string): Promise<T> {
      switch (command) {
        case "get_connection_info":
          return getInfo() as T;
        case "regenerate_token":
          token = "fedcba9876543210fedcba9876543210";
          regenerateCalls += 1;
          return token as T;
        case "list_trusted":
          return [] as T;
        case "get_health":
          return {
            server: { state: "listening", port: 48650, effectivePort: 48650 },
            stubs: [],
          } as T;
        default:
          throw new Error("unsupported test command");
      }
    },
    async listen() {
      return () => undefined;
    },
  };
  return {
    client: createTauriClient(adapter),
    regenerateCount: () => regenerateCalls,
  };
}
