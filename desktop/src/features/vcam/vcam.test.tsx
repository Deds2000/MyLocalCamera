import { act, screen } from "@testing-library/react";
import { renderWithProviders } from "@localcamera/shared/test";
import { describe, expect, it } from "vitest";
import { createMockTauriAdapter, createTauriClient, type VcamStateInfo } from "@/lib/tauri";
import { VcamIndicator } from "./VcamIndicator";

type Reply = VcamStateInfo | Error;

async function setup(initial: Reply) {
  const adapter = createMockTauriAdapter();
  let reply: Reply = initial;
  const client = createTauriClient({
    ...adapter,
    invoke: async <T,>(command: string) => {
      if (command !== "vcam_state") throw new Error("unexpected");
      if (reply instanceof Error) throw reply;
      return reply as T;
    },
  });
  const view = renderWithProviders(<VcamIndicator client={client} intervalMs={20} />);
  await view;
  return { set: (r: Reply) => (reply = r) };
}

const info = (state: VcamStateInfo["state"], consumers = 0, errorCode: string | null = null): VcamStateInfo => ({
  state,
  errorCode,
  consumers,
});

describe("VcamIndicator", () => {
  it("mostra o estado carregando sem inventar dados", async () => {
    const client = createTauriClient({
      ...createMockTauriAdapter(),
      invoke: () => new Promise(() => {}),
    });
    await renderWithProviders(<VcamIndicator client={client} intervalMs={20} />);
    expect(screen.getByTestId("vcam-indicator")).toHaveAccessibleName("Câmera virtual: Câmera virtual");
    expect(screen.queryByText(/Câmera (pronta|em uso|não registrada)/)).not.toBeInTheDocument();
  });
  it.each([
    [info("not_registered"), "Câmera não registrada", "group"],
    [info("registered"), "Câmera pronta", "group"],
    [info("in_use", 2), "Câmera em uso (2)", "group"],
    [info("error", 0, "dll_missing"), "Erro na câmera: DLL ausente", "group"],
  ] as const)("renderiza %j", async (reply, text, role) => {
    await setup(reply);
    const el = await screen.findByRole(role, { name: `Câmera virtual: ${text}` });
    expect(el).toHaveAttribute("tabindex", "0");
    expect(screen.getAllByText(text).length).toBeGreaterThan(0);
    if (reply.state === "error") expect(screen.getByRole("alert")).toHaveTextContent(text);
    else expect(screen.queryByRole("alert")).not.toBeInTheDocument();
  });
  it("sai de 'em uso' quando os consumidores desconectam e entra em erro ao remover a DLL", async () => {
    const { set } = await setup(info("in_use", 1));
    await screen.findByText("Câmera em uso (1)");
    set(info("registered"));
    await screen.findByText("Câmera pronta");
    set(info("error", 0, "registration_lost"));
    expect(await screen.findByRole("alert")).toHaveTextContent("Erro na câmera: Registro removido em uso");
  });
  it("usa o código bruto para causa desconhecida e erro controlado se o comando falha", async () => {
    const { set } = await setup(info("error", 0, "novo_codigo"));
    expect(await screen.findByRole("alert")).toHaveTextContent("Erro na câmera: novo_codigo");
    set(new Error("x"));
    await act(async () => {});
    expect(await screen.findByRole("alert")).toHaveTextContent("Erro na câmera: Estado indisponível");
  });
});
