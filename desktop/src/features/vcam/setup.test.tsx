import { act, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { renderWithProviders } from "@localcamera/shared/test";
import { beforeEach, describe, expect, it } from "vitest";
import {
  createMockTauriAdapter,
  createTauriClient,
  type VcamFixResult,
  type VcamStateInfo,
} from "@/lib/tauri";
import { VcamSetupAssistant } from "./VcamSetupAssistant";

const info = (state: VcamStateInfo["state"]): VcamStateInfo => ({ state, errorCode: null, consumers: 0 });

async function setup(initial: VcamStateInfo["state"], fixReply: VcamFixResult | Error = { code: "ok" }, verifyMs?: number) {
  let state = info(initial);
  let fixCalls = 0;
  const client = createTauriClient({
    ...createMockTauriAdapter(),
    invoke: async <T,>(command: string) => {
      if (command === "vcam_state") return state as T;
      if (command === "vcam_fix") {
        fixCalls++;
        if (fixReply instanceof Error) throw fixReply;
        return fixReply as T;
      }
      throw new Error("unexpected");
    },
  });
  await renderWithProviders(<VcamSetupAssistant client={client} intervalMs={20} verifyMs={verifyMs} />);
  return { setState: (s: VcamStateInfo["state"]) => (state = info(s)), calls: () => fixCalls };
}

describe("VcamSetupAssistant", () => {
  beforeEach(() => sessionStorage.clear());

  it.each(["registered", "in_use", "error"] as const)("não aparece no estado %s", async (s) => {
    await setup(s);
    await act(async () => {
      await new Promise((r) => setTimeout(r, 60));
    });
    expect(screen.queryByTestId("vcam-setup")).not.toBeInTheDocument();
  });

  it("aparece em não registrada; Corrigir ok some quando o estado real vira registrado", async () => {
    const { setState, calls } = await setup("not_registered");
    await screen.findByRole("region", { name: "Registre a câmera virtual" });
    await userEvent.click(screen.getByRole("button", { name: "Corrigir" }));
    expect(await screen.findByText("Instalador concluído. Verificando o registro…")).toBeInTheDocument();
    expect(screen.getByTestId("vcam-setup")).toBeInTheDocument(); // ok sozinho não esconde
    setState("registered");
    await act(async () => {
      await new Promise((r) => setTimeout(r, 80));
    });
    expect(screen.queryByTestId("vcam-setup")).not.toBeInTheDocument();
    expect(calls()).toBe(1);
  });

  it("cancelamento é recuperável: mensagem, tentar novamente manual, sem UAC automático", async () => {
    const { calls } = await setup("not_registered", { code: "cancelled" });
    await userEvent.click(await screen.findByRole("button", { name: "Corrigir" }));
    expect(await screen.findByText(/Permissão negada/)).toBeInTheDocument();
    await act(async () => {
      await new Promise((r) => setTimeout(r, 80));
    });
    expect(calls()).toBe(1);
    const retry = screen.getByRole("button", { name: "Tentar novamente" });
    expect(retry).toBeEnabled();
    await userEvent.click(retry);
    await act(async () => {});
    expect(calls()).toBe(2);
  });

  it("falha mostra a causa e o código de saída", async () => {
    await setup("not_registered", { code: "failed", exitCode: 3 });
    await userEvent.click(await screen.findByRole("button", { name: "Corrigir" }));
    expect(await screen.findByRole("alert")).toHaveTextContent(
      "Não foi possível registrar a câmera: o instalador falhou (código 3)",
    );
    expect(screen.getByRole("button", { name: "Tentar novamente" })).toBeEnabled();
  });

  it("instalador ausente e erro do comando viram causas legíveis", async () => {
    await setup("not_registered", { code: "installer_not_found" });
    await userEvent.click(await screen.findByRole("button", { name: "Corrigir" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("instalador não encontrado");
  });

  it("Depois dispensa e lembra na sessão", async () => {
    await setup("not_registered");
    await userEvent.click(await screen.findByRole("button", { name: "Depois" }));
    expect(screen.queryByTestId("vcam-setup")).not.toBeInTheDocument();
    expect(sessionStorage.getItem("localcamera.vcam.setupDismissed")).toBe("1");
    await setup("not_registered");
    await act(async () => {
      await new Promise((r) => setTimeout(r, 60));
    });
    expect(screen.queryByTestId("vcam-setup")).not.toBeInTheDocument();
  });

  it("ok sem registro detectado volta ao estado de nova tentativa", async () => {
    await setup("not_registered", { code: "ok" }, 80);
    await userEvent.click(await screen.findByRole("button", { name: "Corrigir" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("registro não foi detectado");
    expect(screen.getByRole("button", { name: "Tentar novamente" })).toBeEnabled();
  });

  it("timeout_running mostra que o instalador pode estar rodando", async () => {
    await setup("not_registered", { code: "timeout_running" });
    await userEvent.click(await screen.findByRole("button", { name: "Corrigir" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("ainda pode estar em execução");
  });

  it("sucesso devolve o foco ao indicador da câmera", async () => {
    const ind = document.createElement("div");
    ind.tabIndex = 0;
    ind.dataset.testid = "vcam-indicator";
    document.body.append(ind);
    const { setState } = await setup("not_registered");
    await userEvent.click(await screen.findByRole("button", { name: "Corrigir" }));
    await screen.findByText(/Verificando o registro/);
    setState("registered");
    await waitFor(() => expect(ind).toHaveFocus());
    ind.remove();
  });
});
