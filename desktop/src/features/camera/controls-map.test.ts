import { describe, expect, it } from "vitest";
import { displayToFrame, rotationTotal, type DisplayGeometry, type OutputFit } from "./controls-map";

// Espelha PointMapperTest (Kotlin): quadro 200x100; a view tem o mesmo aspecto do quadro girado.
function map(tx: number, ty: number, rot: number, mirror: boolean, fit: OutputFit = "contain") {
  const swap = rot % 180 !== 0;
  const w = swap ? 100 : 200;
  const h = swap ? 200 : 100;
  const g: DisplayGeometry = {
    elW: w, elH: h, canvasW: w, canvasH: h, frameW: 200, frameH: 100, rotationTotal: rot, mirror, fit,
  };
  return displayToFrame(tx * w, ty * h, g);
}

function expectPt(got: { x: number; y: number } | null, x: number, y: number) {
  expect(got).not.toBeNull();
  expect(got!.x).toBeCloseTo(x, 9);
  expect(got!.y).toBeCloseTo(y, 9);
}

describe("displayToFrame (UT-10.07a)", () => {
  it("centro em todos os giros e espelhos", () => {
    for (const rot of [0, 90, 180, 270]) for (const m of [false, true]) expectPt(map(0.5, 0.5, rot, m), 0.5, 0.5);
  });

  it("tabela dourada: canto superior esquerdo da view (igual ao Kotlin)", () => {
    const golden: [number, boolean, number, number][] = [
      [0, false, 0, 0], [0, true, 1, 0],
      [90, false, 0, 1], [90, true, 0, 0],
      [180, false, 1, 1], [180, true, 0, 1],
      [270, false, 1, 0], [270, true, 1, 1],
    ];
    for (const [rot, m, x, y] of golden) expectPt(map(0, 0, rot, m), x, y);
    expectPt(map(1, 1, 90, false), 1, 0);
  });

  it("ida e volta: projeta (0.25, 0.75) com giro horário e espelho depois", () => {
    const x = 0.25; const y = 0.75;
    for (const rot of [0, 90, 180, 270]) for (const m of [false, true]) {
      const base: [number, number] = rot === 90 ? [1 - y, x] : rot === 180 ? [1 - x, 1 - y] : rot === 270 ? [y, 1 - x] : [x, y];
      const v = base[1];
      const u = m ? 1 - base[0] : base[0];
      expectPt(map(u, v, rot, m), x, y);
    }
  });

  it("giro fora de 360 é normalizado", () => {
    const a = map(0.1, 0.2, 90, false)!;
    const g: DisplayGeometry = { elW: 100, elH: 200, canvasW: 100, canvasH: 200, frameW: 200, frameH: 100, rotationTotal: 450, mirror: false, fit: "contain" };
    const b = displayToFrame(10, 40, g)!;
    expect(b.x).toBeCloseTo(a.x, 9);
    expect(b.y).toBeCloseTo(a.y, 9);
  });

  it("canvas 1920x1080 em elemento de outra proporção: barras do elemento dão null", () => {
    const g: DisplayGeometry = { elW: 960, elH: 720, canvasW: 1920, canvasH: 1080, frameW: 1920, frameH: 1080, rotationTotal: 0, mirror: false, fit: "contain" };
    expect(displayToFrame(480, 10, g)).toBeNull(); // barra superior (imagem 960x540 em y 90..630)
    expectPt(displayToFrame(480, 360, g), 0.5, 0.5);
  });
});

describe("displayToFrame contain/cover (UT-10.07b)", () => {
  const base = { elW: 200, elH: 200, canvasW: 200, canvasH: 200, frameW: 200, frameH: 100, rotationTotal: 0, mirror: false };
  it("contain: barras devolvem null, bordas valem", () => {
    const g: DisplayGeometry = { ...base, fit: "contain" };
    expect(displayToFrame(100, 10, g)).toBeNull();
    expect(displayToFrame(100, 190, g)).toBeNull();
    expectPt(displayToFrame(100, 50, g), 0.5, 0);
  });
  it("contain: barras laterais com view larga", () => {
    const g: DisplayGeometry = { ...base, elW: 400, elH: 100, canvasW: 400, canvasH: 100, fit: "contain" };
    expect(displayToFrame(50, 50, g)).toBeNull();
    expectPt(displayToFrame(100, 50, g), 0, 0.5);
  });
  it("cover recorta", () => {
    const g: DisplayGeometry = { ...base, fit: "cover" };
    expectPt(displayToFrame(0, 100, g), 0.25, 0.5);
    expectPt(displayToFrame(200, 100, g), 0.75, 0.5);
    expectPt(displayToFrame(100, 0, g), 0.5, 0);
  });
  it("dimensões inválidas devolvem null", () => {
    expect(displayToFrame(1, 1, { ...base, elW: 0, fit: "contain" })).toBeNull();
    expect(displayToFrame(1, 1, { ...base, frameW: 0, fit: "contain" })).toBeNull();
    expect(displayToFrame(Number.NaN, 1, { ...base, fit: "contain" })).toBeNull();
  });
});

describe("rotationTotal", () => {
  it("soma módulo 360", () => {
    expect(rotationTotal(270, 180)).toBe(90);
    expect(rotationTotal(0, 0)).toBe(0);
  });
});
