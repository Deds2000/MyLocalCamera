import { renderWithProviders } from "@localcamera/shared/test";
import userEvent from "@testing-library/user-event";
import { screen } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { AudioTab } from "./AudioTab";

describe("AudioTab (F3-T14a2)", () => {
  beforeEach(() => localStorage.clear());

  it("exibe medidor cinza e mantém os controles desabilitados com motivo", async () => {
    const user = userEvent.setup();
    await renderWithProviders(<AudioTab />);

    expect(screen.getByTestId("audio-level-meter")).toBeInTheDocument();
    expect(screen.getByRole("switch", { name: "Microfone do celular" })).toBeDisabled();
    expect(screen.getByRole("slider", { name: "Ganho" })).toBeDisabled();
    expect(screen.getByRole("slider", { name: "Atraso do áudio" })).toBeDisabled();
    expect(screen.getByRole("combobox", { name: "Saída (modo interino)" })).toBeDisabled();

    const microphone = screen.getByRole("group", { name: "Microfone do celular. Disponível na fase 8." });
    await user.hover(microphone);
    expect(await screen.findByRole("tooltip")).toHaveTextContent("Disponível na fase 8.");
  });
});
