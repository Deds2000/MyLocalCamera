import { describe, expect, it } from "vitest";
import { fpsOptions, resolutionOptions } from "./caps-options";
import type { CameraCapsInfo } from "@/lib/tauri";

function capsFor(facing: string, modes: { w: number; h: number; fps: number[] }[]): CameraCapsInfo[] {
  return [{ facing, modes }];
}

describe("caps-options (F6-T05)", () => {
  it("ordena as resoluções do maior para o menor", () => {
    const caps = capsFor("back", [
      { w: 1280, h: 720, fps: [30] },
      { w: 1920, h: 1080, fps: [30] },
      { w: 640, h: 360, fps: [30] },
    ]);
    expect(resolutionOptions(caps, "back").map((option) => option.label)).toEqual(["1080p", "720p", "360p"]);
  });

  it("descarta modos que não são 16:9 (ex.: 4:3 640x480) e acima de 1080p", () => {
    const caps = capsFor("back", [
      { w: 640, h: 480, fps: [30] }, // 4:3 → fora
      { w: 1440, h: 1080, fps: [30] }, // 4:3 → fora
      { w: 3840, h: 2160, fps: [30] }, // 16:9, mas h > 1080 → fora
      { w: 1280, h: 720, fps: [30] }, // 16:9 ≤ 1080 → dentro
    ]);
    expect(resolutionOptions(caps, "back").map((option) => option.id)).toEqual(["1280x720"]);
  });

  it("junta duas entradas do mesmo w×h (dedup) e reúne os fps", () => {
    const caps = capsFor("back", [
      { w: 1920, h: 1080, fps: [30] },
      { w: 1920, h: 1080, fps: [60] },
    ]);
    const options = resolutionOptions(caps, "back");
    expect(options).toHaveLength(1);
    expect(options[0]).toMatchObject({ id: "1920x1080", w: 1920, h: 1080, label: "1080p" });
    expect(fpsOptions(caps, "back", 1920, 1080)).toEqual([30, 60]);
  });

  it("face inexistente devolve listas vazias", () => {
    const caps = capsFor("back", [{ w: 1280, h: 720, fps: [30] }]);
    expect(resolutionOptions(caps, "front")).toEqual([]);
    expect(fpsOptions(caps, "front", 1280, 720)).toEqual([]);
  });
});