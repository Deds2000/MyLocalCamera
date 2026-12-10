// F5-T10 — RTL da tela "PCs conhecidos" (ui/mobile.md §3.9; cartão, UT-5.11
// mobile). Cobre: vazio (EmptyState + Escanear), 1 PC, vários PCs, "visto
// há…", Esquecer → AlertDialog → confirma (chama o nativo `forgetPc` e só
// depois limpa a lista) e cancela (não chama), Conectar → connect nativo com
// `pcId` (a cadeia F5-T09 é nativa — sem lógica duplicada no React) e idioma
// en. **Unitário** (RTL + plugin fake) — não aprova teste de aparelho: o
// AT-5.08 roda no Samsung real (`scripts/tests/fase-5/Test-LcForgetPc.ps1`).

import { screen, waitFor, within } from "@testing-library/react";
import { renderWithProviders } from "@localcamera/shared/test";
import { describe, expect, it, vi } from "vitest";
import App from "@/App";
import type { LocalCameraApi, StoredKnownPc } from "@/plugins/LocalCamera";
import { AppProvider } from "@/state/AppProvider";
import { initialState, type AppState } from "@/state/connection";

const PC_A: StoredKnownPc = {
  pcId: "11111111-1111-4111-8111-111111111111",
  name: "ANDRE-PC",
  hosts: ["192.168.15.20"],
  port: 48650,
  lastAccessed: Date.now() - 2 * 3600_000, // "visto há 2 horas"
};
const PC_B: StoredKnownPc = {
  pcId: "22222222-2222-4222-8222-222222222222",
  name: "OUTRO-PC",
  hosts: ["192.168.15.21"],
  port: 48650,
  lastAccessed: null, // nunca conectado → sem linha "visto há…"
};

const allGranted = { camera: "granted", mic: "granted", notifications: "granted" } as const;

function knownPcsState(): AppState {
  return {
    ...initialState,
    permissions: { ...allGranted },
    permissionsDone: true,
    route: "knownPcs",
  };
}

/** Plugin fake: `getKnownPcs` devolve o fixture; captura connect/forgetPc. */
function fakePlugin(pcs: StoredKnownPc[]) {
  const connect = vi.fn(async (): Promise<void> => {});
  const forgetPc = vi.fn(async (): Promise<void> => {});
  const api = {
    getCapabilities: async (): Promise<{ caps: unknown }> => ({ caps: {} }),
    connect,
    disconnect: async (): Promise<void> => {},
    getState: async (): Promise<{ state: string }> => ({ state: "" }),
    getKnownPcs: async () => ({ pcs }),
    forgetPc,
    getPermissions: async () => ({ ...allGranted }),
    requestPermission: async () => ({ status: "granted" }),
    openPermissionSettings: async (): Promise<void> => {},
    addListener: async () => ({ remove: async (): Promise<void> => {} }),
  } as unknown as LocalCameraApi;
  return { api, connect, forgetPc };
}

async function renderScreen(pcs: StoredKnownPc[], lng: "pt-BR" | "en" = "pt-BR") {
  const fake = fakePlugin(pcs);
  await renderWithProviders(
    <AppProvider initialState={knownPcsState()} localCamera={fake.api}>
      <App />
    </AppProvider>,
    lng,
  );
  return fake;
}

describe("Tela PCs conhecidos (§3.9, UT-5.11 mobile)", () => {
  it("vazio: EmptyState + botão Escanear", async () => {
    await renderScreen([]);
    expect(await screen.findByText("Nenhum PC pareado ainda.")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Escanear QR code" })).toBeEnabled();
  });

  it("1 PC: nome, 'visto há…', Conectar e Esquecer", async () => {
    await renderScreen([PC_A]);
    expect(await screen.findByText("ANDRE-PC")).toBeInTheDocument();
    expect(screen.getByText("visto há 2 horas")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Conectar" })).toBeEnabled();
    expect(screen.getByRole("button", { name: "Esquecer" })).toBeEnabled();
  });

  it("vários PCs: um cartão por PC; sem lastSeen não há 'visto há…'", async () => {
    await renderScreen([PC_A, PC_B]);
    expect(await screen.findByText("ANDRE-PC")).toBeInTheDocument();
    expect(screen.getByText("OUTRO-PC")).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Conectar" })).toHaveLength(2);
    expect(screen.getAllByText(/visto há/)).toHaveLength(1);
  });

  it("Esquecer → confirmar: chama o nativo e a lista limpa", async () => {
    const fake = await renderScreen([PC_A]);
    // A lista chega após o refresh assíncrono (`knownPcsLoading`).
    await screen.findByText("ANDRE-PC");
    screen.getByRole("button", { name: "Esquecer" }).click();
    const dialog = await screen.findByRole("dialog");
    expect(
      within(dialog).getByText('Esquecer "ANDRE-PC"? Será preciso escanear o QR e aprovar de novo.'),
    ).toBeInTheDocument();
    within(dialog).getByRole("button", { name: "Esquecer" }).click();
    await waitFor(() => expect(fake.forgetPc).toHaveBeenCalledWith({ pcId: PC_A.pcId }));
    // Só depois do sucesso nativo a UI remove (AppProvider: falha → recarrega).
    expect(await screen.findByText("Nenhum PC pareado ainda.")).toBeInTheDocument();
  });

  it("Esquecer → cancelar: não chama o nativo e a lista fica", async () => {
    const fake = await renderScreen([PC_A]);
    await screen.findByText("ANDRE-PC");
    screen.getByRole("button", { name: "Esquecer" }).click();
    const dialog = await screen.findByRole("dialog");
    within(dialog).getByRole("button", { name: "Cancelar" }).click();
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    expect(fake.forgetPc).not.toHaveBeenCalled();
    expect(screen.getByText("ANDRE-PC")).toBeInTheDocument();
  });

  it("Conectar usa o caminho nativo com `pcId` (a cadeia F5-T09 é nativa)", async () => {
    const fake = await renderScreen([PC_A]);
    await screen.findByText("ANDRE-PC");
    screen.getByRole("button", { name: "Conectar" }).click();
    await waitFor(() => expect(fake.connect).toHaveBeenCalledTimes(1));
    // PC conhecido só envia `pcId` — host/token não trafegam em JS.
    expect(fake.connect).toHaveBeenCalledWith({ pcId: PC_A.pcId });
  });

  it("idioma en: título, ação e 'visto há…' traduzidos", async () => {
    await renderScreen([PC_A], "en");
    expect(await screen.findByRole("heading", { name: "My PCs" })).toBeInTheDocument();
    expect(screen.getByText("seen 2 hours ago")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Forget" })).toBeEnabled();
  });
});
