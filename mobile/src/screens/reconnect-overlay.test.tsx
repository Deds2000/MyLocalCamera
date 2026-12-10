// F5-T09 — sobreposição de reconexão etapa a etapa (ui/mobile.md §3.8) e a
// ponte do evento nativo `reconnectStage` → reducer → overlay.
//
// Cobre: etapa padrão (mDNS em andamento), `lastAddresses`, `failed`
// (ações Escanear QR/Manual — cartão F5-T09, passo 3) e a integração com o
// plugin fake (connectionChanged{reconnecting} + reconnectStage). Arquivo
// nomeado com "reconnect" para o filtro do cartão:
// `pnpm --filter mobile test -- reconnect`.

import { act, screen, waitFor, within } from "@testing-library/react";
import { renderWithProviders } from "@localcamera/shared/test";
import { describe, expect, it } from "vitest";
import App from "@/App";
import type { LocalCameraApi } from "@/plugins/LocalCamera";
import { AppProvider } from "@/state/AppProvider";
import {
  initialState,
  type AppState,
  type Connection,
  type ReconnectStageCode,
  type Target,
} from "@/state/connection";

const TARGET: Target = {
  name: "DESKTOP-X",
  host: "192.168.0.10",
  port: 48650,
  rawUri: null,
  token: null,
};

const allGranted = { camera: "granted", mic: "granted", notifications: "granted" } as const;

function renderApp(state: AppState, localCamera?: LocalCameraApi) {
  return renderWithProviders(
    <AppProvider initialState={state} localCamera={localCamera}>
      <App />
    </AppProvider>,
  );
}

function reconnectingState(stage?: ReconnectStageCode): AppState {
  const connection: Connection = stage
    ? { kind: "reconnecting", target: TARGET, stage }
    : { kind: "reconnecting", target: TARGET };
  return {
    ...initialState,
    permissions: { ...allGranted },
    permissionsDone: true,
    connection,
  };
}

/** Plugin fake que captura os listeners por evento (ponte `reconnectStage`). */
function fakePluginWithEvents() {
  const buckets = new Map<string, Set<(e: unknown) => void>>();
  const api = {
    getCapabilities: async (): Promise<{ caps: unknown }> => ({ caps: {} }),
    connect: async (): Promise<void> => {},
    disconnect: async (): Promise<void> => {},
    getState: async (): Promise<{ state: string }> => ({ state: "" }),
    getKnownPcs: async () => ({ pcs: [] }),
    forgetPc: async (): Promise<void> => {},
    getPermissions: async () => ({
      // `granted`: o AppProvider despacha `PERMISSION` ao montar — com
      // "prompt" a tela cairia em Permissões (§3.1) e esconderia o stream.
      camera: "granted",
      mic: "granted",
      notifications: "granted",
    }),
    requestPermission: async () => ({ status: "granted" }),
    openPermissionSettings: async (): Promise<void> => {},
    addListener: async (name: string, fn: (e: unknown) => void) => {
      let set = buckets.get(name);
      if (!set) {
        set = new Set();
        buckets.set(name, set);
      }
      set.add(fn);
      return {
        remove: async () => {
          buckets.get(name)?.delete(fn);
        },
      };
    },
  } as unknown as LocalCameraApi;
  return {
    api,
    emit: (name: string, e: unknown): void => {
      for (const fn of buckets.get(name) ?? []) fn(e);
    },
    listenerCount: (name: string): number => buckets.get(name)?.size ?? 0,
  };
}

describe("Sobreposição de reconexão — etapa da cadeia (F5-T09, §3.8)", () => {
  // O `LiveRing` da tela também usa role="status" — a consulta da etapa é
  // dentro do diálogo da sobreposição (única lá).
  const dialog = () => screen.getByRole("dialog", { name: "Reconectando" });
  const stageStatus = () => within(dialog()).getByRole("status");

  it("sem etapa ainda: mDNS em andamento + Escanear/Cancelar", async () => {
    await renderApp(reconnectingState());
    expect(dialog()).toBeInTheDocument();
    expect(stageStatus()).toHaveTextContent("Procurando o PC na rede…");
    expect(screen.getByRole("button", { name: "Escanear QR code" })).toBeEnabled();
    expect(screen.getByRole("button", { name: "Cancelar" })).toBeEnabled();
    expect(screen.queryByRole("button", { name: "Inserir manualmente" })).toBeNull();
  });

  it("etapa lastAddresses: mDNS concluído, endereços em andamento", async () => {
    await renderApp(reconnectingState("lastAddresses"));
    expect(stageStatus()).toHaveTextContent("Tentando os últimos endereços…");
    // A lista mantém as 3 etapas: "Procurando…" continua como item
    // concluído (ocorrência única no diálogo — a região viva mostra a
    // etapa atual, "Tentando…").
    expect(within(dialog()).getAllByText("Procurando o PC na rede…")).toHaveLength(1);
    expect(screen.getByRole("button", { name: "Cancelar" })).toBeInTheDocument();
  });

  it("etapa failed: 'Não encontramos o PC' + Escanear QR/Manual (cartão, passo 3)", async () => {
    await renderApp(reconnectingState("failed"));
    expect(stageStatus()).toHaveTextContent("Não encontramos o PC.");
    expect(screen.getByRole("button", { name: "Escanear QR code" })).toBeEnabled();
    expect(screen.getByRole("button", { name: "Inserir manualmente" })).toBeEnabled();
    expect(screen.queryByRole("button", { name: "Cancelar" })).toBeNull();
  });

  it("streaming não mostra a sobreposição", async () => {
    await renderApp({
      ...initialState,
      permissions: { ...allGranted },
      permissionsDone: true,
      connection: { kind: "streaming", target: TARGET },
    });
    expect(screen.queryByRole("dialog", { name: "Reconectando" })).toBeNull();
  });

  it("ponte: connectionChanged{reconnecting} + reconnectStage movem a etapa", async () => {
    const fake = fakePluginWithEvents();
    await act(async () => {
      await renderApp(
        {
          ...initialState,
          permissions: { ...allGranted },
          permissionsDone: true,
          connection: { kind: "streaming", target: TARGET },
        },
        fake.api,
      );
    });
    expect(screen.queryByRole("dialog", { name: "Reconectando" })).toBeNull();
    // Instrumentação: os listeners do AppProvider precisam estar registrados
    // antes do emit (senão o evento se perde e a falha parece de reducer).
    expect(fake.listenerCount("connectionChanged")).toBeGreaterThan(0);
    expect(fake.listenerCount("reconnectStage")).toBeGreaterThan(0);

    await act(async () => {
      fake.emit("connectionChanged", { state: "reconnecting" });
    });
    await waitFor(() => expect(stageStatus()).toHaveTextContent("Procurando o PC na rede…"));

    await act(async () => {
      fake.emit("reconnectStage", { stage: "lastAddresses" });
    });
    await waitFor(() =>
      expect(stageStatus()).toHaveTextContent("Tentando os últimos endereços…"),
    );

    await act(async () => {
      fake.emit("reconnectStage", { stage: "failed" });
    });
    await waitFor(() => expect(stageStatus()).toHaveTextContent("Não encontramos o PC."));
    expect(screen.getByRole("button", { name: "Inserir manualmente" })).toBeInTheDocument();
  });
});
