import { act, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { renderWithProviders } from "@localcamera/shared/test";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { createMockTauriAdapter, createTauriClient } from "@/lib/tauri";
import { createAppStore, type DesktopConnectionState } from "@/store";
import { UsbDeviceList } from "./UsbDeviceList";

const PHONE = {
  serialShort: "A2HR",
  state: "device",
  model: "SM-F946B",
  product: null,
  transportId: 1,
};

/** Cliente falso só para a lista USB: adb encontrado por padrão; `adb_connect` e
 * `set_usb_auto_connect` (F5-T11) espionados. */
function usbClient(
  options: {
    adbStatus?: unknown;
    devices?: unknown[];
    connect?: (serialShortId: string) => Promise<unknown>;
    autoConnect?: (enabled: boolean) => Promise<unknown>;
  } = {},
) {
  const mock = createMockTauriAdapter();
  const connect = vi.fn(options.connect ?? (() => Promise.resolve(undefined)));
  const autoConnect = vi.fn(options.autoConnect ?? (() => Promise.resolve(undefined)));
  const client = createTauriClient({
    ...mock,
    invoke: async <T,>(command: string, args?: Record<string, unknown>): Promise<T> => {
      if (command === "adb_status" || command === "set_adb_path") {
        return (options.adbStatus ?? { state: "found", source: "path", version: "37.0.1" }) as T;
      }
      if (command === "adb_devices") {
        return {
          status: "tracking",
          restartCount: 0,
          lastOutcome: "",
          history: [],
          devices: options.devices ?? [],
        } as T;
      }
      if (command === "adb_connect") return connect(args?.serialShortId as string) as T;
      if (command === "set_usb_auto_connect") return autoConnect(args?.enabled as boolean) as T;
      return mock.invoke<T>(command, args);
    },
  });
  return { store: createAppStore(client), connect, autoConnect };
}

describe("UsbDeviceList (F5-T04, UT-5.11)", () => {
  beforeEach(() => {
    localStorage.clear();
  });

  it("estado device mostra Pronto + Conectar habilitado; clique chama adb_connect com o serial curto", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({ devices: [PHONE] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    const row = await screen.findByTestId("usb-device-row");
    expect(row).toHaveTextContent("SM-F946B");
    expect(row).toHaveTextContent("Série A2HR");
    expect(screen.getByTestId("usb-device-badge")).toHaveTextContent("Pronto");
    expect(screen.getByRole("switch")).toBeEnabled(); // F5-T11: interruptor habilitado
    expect(screen.getByRole("switch")).toHaveAttribute("aria-checked", "false"); // padrão desligado
    const button = screen.getByRole("button", { name: "Conectar" });
    expect(button).toBeEnabled();
    await user.click(button);
    await waitFor(() => expect(fixture.connect).toHaveBeenCalledWith("A2HR"));
  });

  it("unauthorized mostra a ajuda e desabilita Conectar", async () => {
    const fixture = usbClient({ devices: [{ ...PHONE, state: "unauthorized" }] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    const row = await screen.findByTestId("usb-device-row");
    expect(screen.getByTestId("usb-device-badge")).toHaveTextContent("Autorize no celular");
    expect(row).toHaveTextContent('Toque em "Permitir"');
    expect(screen.getByRole("button", { name: "Conectar" })).toBeDisabled();
  });

  it("offline fica muted e desabilita Conectar", async () => {
    const fixture = usbClient({ devices: [{ ...PHONE, state: "offline" }] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    await screen.findByTestId("usb-device-row");
    expect(screen.getByTestId("usb-device-badge")).toHaveTextContent("Offline");
    expect(screen.getByRole("button", { name: "Conectar" })).toBeDisabled();
  });

  it("lista vazia mostra ajuda de depuração USB e a dica de driver do fabricante", async () => {
    const fixture = usbClient({ devices: [] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    const empty = await screen.findByTestId("usb-empty-card");
    expect(empty).toHaveTextContent("Ative a depuração USB no celular");
    expect(empty).toHaveTextContent("driver USB do fabricante");
  });

  it("ADB ausente mostra a mensagem explicativa, sem botão de download, e leva a Ajustes", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({ adbStatus: { state: "absent" } });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    expect(await screen.findByTestId("adb-missing-card")).toHaveTextContent(
      "O ADB (Android Debug Bridge) não foi encontrado.",
    );
    expect(screen.queryByRole("button", { name: /Baixar|platform-tools|download/i })).toBeNull();
    await user.click(screen.getByRole("button", { name: "Abrir Ajustes" }));
    expect(fixture.store.getState().ui.activeTab).toBe("settings");
  });

  it("enquanto adb_connect roda mostra Conectando… com spinner e volta ao normal", async () => {
    const user = userEvent.setup();
    let release: (() => void) | undefined;
    const fixture = usbClient({
      devices: [PHONE],
      connect: () =>
        new Promise<void>((resolve) => {
          release = resolve;
        }),
    });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    await user.click(await screen.findByRole("button", { name: "Conectar" }));
    expect(await screen.findByTestId("usb-device-badge")).toHaveTextContent("Conectando…");
    expect(screen.getByRole("status")).toBeInTheDocument();
    release?.();
    await waitFor(() => expect(screen.getByTestId("usb-device-badge")).toHaveTextContent("Pronto"));
  });

  it.each([
    ["reverse_port_busy", "já está em uso"],
    ["adb_timeout", "não respondeu a tempo"],
  ])(
    "erro %s mostra a mensagem por chave na própria linha, com Conectar habilitado",
    async (code, expected) => {
      const user = userEvent.setup();
      const fixture = usbClient({ devices: [PHONE], connect: () => Promise.reject(code) });
      await renderWithProviders(<UsbDeviceList store={fixture.store} />);
      await user.click(await screen.findByRole("button", { name: "Conectar" }));
      expect(await screen.findByTestId("usb-connect-error")).toHaveTextContent(expected);
      expect(screen.getByRole("button", { name: "Conectar" })).toBeEnabled();
    },
  );

  it("erro desconhecido cai na mensagem genérica", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({
      devices: [PHONE],
      connect: () => Promise.reject(new Error("boom")),
    });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    await user.click(await screen.findByRole("button", { name: "Conectar" }));
    expect(await screen.findByTestId("usb-connect-error")).toHaveTextContent(
      "Falha ao conectar pelo USB",
    );
  });

  it("em inglês usa as mensagens equivalentes (badge, série e erro)", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({
      devices: [PHONE],
      connect: () => Promise.reject("reverse_port_busy"),
    });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />, "en");
    expect(await screen.findByTestId("usb-device-badge")).toHaveTextContent("Ready");
    expect(screen.getByText("Serial A2HR")).toBeInTheDocument();
    await user.click(screen.getByRole("button", { name: "Connect" }));
    expect(await screen.findByTestId("usb-connect-error")).toHaveTextContent("already in use");
  });

  it("F5-T05: aparelho que saiu do tracker vira linha fantasma 'Reconectando…'", async () => {
    const fixture = usbClient({ devices: [PHONE] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    await screen.findByTestId("usb-device-row");
    act(() => {
      fixture.store.getState().applyUsbDevices([]);
      fixture.store.getState().applyUsbLifecycle({ serialShort: "A2HR", state: "reconnecting" });
    });
    const ghost = await screen.findByTestId("usb-lifecycle-row");
    expect(ghost).toHaveAttribute("data-lifecycle", "reconnecting");
    expect(ghost).toHaveTextContent("Reconectando…");
    expect(ghost).toHaveTextContent("Série A2HR");
    expect(screen.queryByRole("button", { name: "Conectar" })).toBeNull();
  });

  it("F5-T05: aparelho que não volta no prazo vira 'Aparelho removido'", async () => {
    const fixture = usbClient({ devices: [] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    act(() => {
      fixture.store.getState().applyUsbLifecycle({ serialShort: "A2HR", state: "removed" });
    });
    const ghost = await screen.findByTestId("usb-lifecycle-row");
    expect(ghost).toHaveAttribute("data-lifecycle", "removed");
    expect(ghost).toHaveTextContent("Aparelho removido");
  });

  it("F5-T05: aparelho que volta como device limpa o lifecycle e mostra Pronto", async () => {
    const fixture = usbClient({ devices: [] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    act(() => {
      fixture.store.getState().applyUsbLifecycle({ serialShort: "A2HR", state: "reconnecting" });
    });
    await screen.findByTestId("usb-lifecycle-row");
    act(() => {
      fixture.store.getState().applyUsbDevices([PHONE]);
    });
    await waitFor(() => expect(screen.queryByTestId("usb-lifecycle-row")).toBeNull());
    expect(screen.getByTestId("usb-device-badge")).toHaveTextContent("Pronto");
  });

  it("F5-T05/FT-5.09: device_locked_or_asleep orienta desbloquear a tela", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({
      devices: [PHONE],
      connect: () => Promise.reject("device_locked_or_asleep"),
    });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    await user.click(await screen.findByRole("button", { name: "Conectar" }));
    expect(await screen.findByTestId("usb-connect-error")).toHaveTextContent("Desbloqueie a tela");
  });

  it("device_not_paired orienta parear de novo (não desbloquear)", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({
      devices: [PHONE],
      connect: () => Promise.reject("device_not_paired"),
    });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    await user.click(await screen.findByRole("button", { name: "Conectar" }));
    const error = await screen.findByTestId("usb-connect-error");
    expect(error).toHaveTextContent("Pareie de novo");
    expect(error).not.toHaveTextContent("Desbloqueie");
  });
});

describe("F5-T11: conectar automaticamente ao plugar", () => {
  beforeEach(() => {
    localStorage.clear();
  });

  it("interruptor liga/desliga: persiste em localStorage e avisa o backend", async () => {
    const user = userEvent.setup();
    const fixture = usbClient({ devices: [PHONE] });
    await renderWithProviders(<UsbDeviceList store={fixture.store} />);
    const sw = await screen.findByTestId("usb-auto-connect-switch");
    expect(sw).toHaveAttribute("aria-checked", "false"); // padrão desligado
    await user.click(sw);
    await waitFor(() => expect(fixture.autoConnect).toHaveBeenLastCalledWith(true));
    expect(localStorage.getItem("usb-auto-connect")).toBe("true");
    expect(fixture.store.getState().settings.usbAutoConnect).toBe(true);
    await user.click(sw);
    await waitFor(() => expect(fixture.autoConnect).toHaveBeenLastCalledWith(false));
    expect(localStorage.getItem("usb-auto-connect")).toBe("false");
    expect(fixture.store.getState().settings.usbAutoConnect).toBe(false);
  });

  it("preferência salva é relida como ligada na inicialização", async () => {
    localStorage.setItem("usb-auto-connect", "true");
    const fixture = usbClient({ devices: [PHONE] });
    expect(fixture.store.getState().settings.usbAutoConnect).toBe(true);
  });

  it("evento usb-auto-connect sem sessão ativa roda o fluxo adb_connect", async () => {
    const fixture = usbClient({ devices: [PHONE] });
    await fixture.store.getState().handleUsbAutoConnect("A2HR");
    await waitFor(() => expect(fixture.connect).toHaveBeenCalledWith("A2HR"));
  });

  it.each(["connected", "connecting", "pending"])(
    "evento usb-auto-connect com sessão %s não dispara conexão duplicada",
    async (state) => {
      const fixture = usbClient({ devices: [PHONE] });
      fixture.store.setState((current) => ({
        connection: {
          ...current.connection,
          state: state as DesktopConnectionState,
        },
      }));
      await fixture.store.getState().handleUsbAutoConnect("A2HR");
      expect(fixture.connect).not.toHaveBeenCalled();
    },
  );
});
