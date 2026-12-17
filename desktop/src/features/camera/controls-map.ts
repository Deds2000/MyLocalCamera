// F10-T10 (D6): toque no preview -> ponto normalizado no quadro codificado.
// Inversa do que o `compose` (Rust) faz: giro total horário, depois espelho no
// quadro girado, depois fit (contain/cover) no canvas. Mesma tabela dourada do
// PointMapper (Kotlin, UT-10.03).
export type OutputFit = "contain" | "cover";

export interface DisplayGeometry {
  /** Tamanho do elemento (canvas HTML) em px de tela. */
  elW: number;
  elH: number;
  /** Canvas de saída composto (1920x1080) mostrado no elemento. */
  canvasW: number;
  canvasH: number;
  /** Quadro codificado como o decodificador o entrega (sem giro). */
  frameW: number;
  frameH: number;
  /** rotationHint + rotação do usuário da câmera ativa. */
  rotationTotal: number;
  mirror: boolean;
  fit: OutputFit;
}

export interface FramePoint { x: number; y: number }

/** Retângulo de `w`x`h` centrado em `boxW`x`boxH`, escala contain ou cover. */
function fitScale(w: number, h: number, boxW: number, boxH: number, fit: OutputFit): number {
  const sx = boxW / w;
  const sy = boxH / h;
  return fit === "contain" ? Math.min(sx, sy) : Math.max(sx, sy);
}

/** Posição normalizada (0..1) de `p` num retângulo `w`x`h` de escala `s` centrado em `boxW`x`boxH`. */
function normalized(p: number, size: number, box: number): number {
  return (p - (box - size) / 2) / size;
}

export function displayToFrame(px: number, py: number, g: DisplayGeometry): FramePoint | null {
  const dims = [px, py, g.elW, g.elH, g.canvasW, g.canvasH, g.frameW, g.frameH];
  if (!dims.every(Number.isFinite)) return null;
  if (g.elW <= 0 || g.elH <= 0 || g.canvasW <= 0 || g.canvasH <= 0 || g.frameW <= 0 || g.frameH <= 0) return null;
  const rot = ((Math.round(g.rotationTotal / 90) % 4) + 4) % 4 * 90;

  // 1) elemento -> canvas (o elemento mostra o canvas inteiro, com barras se a proporção diferir).
  const es = fitScale(g.canvasW, g.canvasH, g.elW, g.elH, "contain");
  const cu = normalized(px, g.canvasW * es, g.elW);
  const cv = normalized(py, g.canvasH * es, g.elH);
  if (cu < 0 || cu > 1 || cv < 0 || cv > 1) return null;
  const cx = cu * g.canvasW;
  const cy = cv * g.canvasH;

  // 2) canvas -> quadro girado (desfaz fit; barras do contain = fora da imagem).
  const swap = rot % 180 !== 0;
  const dw = swap ? g.frameH : g.frameW;
  const dh = swap ? g.frameW : g.frameH;
  const fs = fitScale(dw, dh, g.canvasW, g.canvasH, g.fit);
  const u0 = normalized(cx, dw * fs, g.canvasW);
  const v = normalized(cy, dh * fs, g.canvasH);
  if (u0 < 0 || u0 > 1 || v < 0 || v > 1) return null;

  // 3) desfaz espelho (aplicado após o giro) e depois o giro horário.
  const u = g.mirror ? 1 - u0 : u0;
  switch (rot) {
    case 90: return { x: v, y: 1 - u };
    case 180: return { x: 1 - u, y: 1 - v };
    case 270: return { x: 1 - v, y: u };
    default: return { x: u, y: v };
  }
}

/** Giro total aplicado no preview/compose: rotationHint do quadro + rotação do usuário da câmera ativa. */
export function rotationTotal(hint: number, user: number): number {
  return (((hint + user) % 360) + 360) % 360;
}
