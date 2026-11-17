import { waitFor } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { PreviewPlayer } from "./preview-player";
import { createCanvas, imageBitmapFromBlob, mockTransport } from "./preview-player.test-helpers";

describe("FT-3.03 — retenção do último JPEG durante reconfiguração da fonte", () => {
  it("mantém o canvas durante a lacuna e desenha o próximo JPEG sem reiniciar", async () => {
    const { canvas, context, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);

    await player.start();
    send(41); // JPEG do produto: destino constante 960×540.
    await waitFor(() => expect(drawn).toEqual([41]));

    // A fonte pode estar entre SPS/quadros; o frontend só recebe JPEGs,
    // não uma nova dimensão alvo para o canvas durante essa lacuna.
    let width = canvas.width;
    let height = canvas.height;
    const widthWrite = vi.fn((next: number) => {
      width = next;
    });
    const heightWrite = vi.fn((next: number) => {
      height = next;
    });
    Object.defineProperty(canvas, "width", {
      configurable: true,
      get: () => width,
      set: widthWrite,
    });
    Object.defineProperty(canvas, "height", {
      configurable: true,
      get: () => height,
      set: heightWrite,
    });

    expect(width).toBe(320 * window.devicePixelRatio);
    expect(height).toBe(180 * window.devicePixelRatio);
    expect(drawn).toEqual([41]);
    expect(context.clearRect).not.toHaveBeenCalled();

    send(42);
    await waitFor(() => expect(drawn).toEqual([41, 42]));
    expect(widthWrite).not.toHaveBeenCalled();
    expect(heightWrite).not.toHaveBeenCalled();
    expect(context.clearRect).not.toHaveBeenCalled();
    expect(transport.start).toHaveBeenCalledOnce();
    await player.stop();
  });
});
