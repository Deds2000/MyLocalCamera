import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { screen } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { createAppStore } from "@/store";
import { CameraTab } from "./CameraTab";

describe("CameraTab (F3-T14a2)", () => {
  beforeEach(() => localStorage.clear());

  it("mantém espelhar e rotação locais funcionais", async () => {
    const user = userEvent.setup();
    const store = createAppStore();
    await renderWithProviders(<CameraTab store={store} />);

    await user.click(screen.getByRole("switch", { name: "Espelhar" }));
    await user.click(screen.getByRole("radio", { name: "90°" }));

    expect(store.getState().ui).toMatchObject({ mirror: true, rotation: 90 });
    expect(screen.getAllByText("Aplicado no PC")).toHaveLength(2);
  });

  it("desabilita controles remotos e explica a fase ao focar", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<CameraTab store={createAppStore()} />);

    const source = screen.getByRole("group", { name: "Câmera. Disponível na fase 6." });
    expect(screen.getByRole("combobox", { name: "Câmera" })).toBeDisabled();
    await user.hover(source);
    expect(await screen.findByRole("tooltip")).toHaveTextContent("Disponível na fase 6.");
  });
});
