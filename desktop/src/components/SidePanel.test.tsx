import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { createAppStore } from "@/store";
import { SidePanel } from "./SidePanel";

describe("SidePanel (F3-T14a2)", () => {
  beforeEach(() => localStorage.clear());

  it("renderiza as quatro abas, troca o conteúdo e persiste a seleção", async () => {
    const user = userEvent.setup();
    const store = createAppStore();
    const view = await renderWithProviders(<SidePanel width={1280} store={store} />);

    expect(screen.getAllByRole("tab")).toHaveLength(4);
    expect(screen.getByTestId("connection-tab")).toBeInTheDocument();
    await user.click(screen.getByRole("tab", { name: "Câmera" }));
    expect(await screen.findByTestId("camera-tab")).toBeInTheDocument();
    expect(store.getState().ui.activeTab).toBe("camera");
    await waitFor(() => expect(localStorage.getItem("active-tab")).toBe("camera"));

    view.unmount();
    const restored = createAppStore();
    await renderWithProviders(<SidePanel width={1280} store={restored} />);
    expect(screen.getByTestId("camera-tab")).toBeInTheDocument();
  });

  it("usa ícones com tooltip quando a janela fica abaixo de 1100 px", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<SidePanel width={1050} store={createAppStore()} />);

    const cameraTab = screen.getByRole("tab", { name: "Câmera" });
    expect(screen.getByTestId("side-panel")).toHaveAttribute("data-compact", "true");
    expect(cameraTab).toHaveTextContent("");
    await user.hover(cameraTab);
    expect(await screen.findByRole("tooltip")).toHaveTextContent("Câmera");
  });

  it("mantém rótulos quando a largura é exatamente 1100 px", async () => {
    await renderWithProviders(<SidePanel width={1100} store={createAppStore()} />);

    expect(screen.getByTestId("side-panel")).toHaveAttribute("data-compact", "false");
    expect(screen.getByRole("tab", { name: "Conexão" })).toHaveTextContent("Conexão");
  });
});
