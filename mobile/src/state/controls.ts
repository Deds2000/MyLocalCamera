// F10-T09 — seleção de caps/estado dos controles de câmera (fonte única: caps do HELLO + STATE).

import type { CameraControlsCaps, ControlsState } from "@localcamera/shared/protocol";
import type { StreamInfo } from "@/state/connection";

export const LENS_KINDS = ["ultrawide", "main", "tele"] as const;
export type LensKind = (typeof LENS_KINDS)[number];

export function isLensKind(kind: string): kind is LensKind {
  return (LENS_KINDS as readonly string[]).includes(kind);
}

/** Caps de controles da câmera ativa; `null` = celular antigo/câmera sem controles (a UI some). */
export function activeControlsCaps(stream: StreamInfo): CameraControlsCaps | null {
  const caps = stream.controlsCaps[stream.camera];
  if (!caps) return null;
  return caps.zoom || caps.ev || caps.aeLock || caps.focus ? caps : null;
}

export interface ZoomMark {
  value: number;
  /** Lente que começa nesta marca; `null` = só o fim da faixa (zoom digital). */
  lens: LensKind | null;
}

/** Marcas do slider: o `from` de cada lente existente e o máximo (ex.: 0,5 / 1 / 3). */
export function zoomMarks(caps: CameraControlsCaps): ZoomMark[] {
  const z = caps.zoom;
  if (!z) return [];
  const marks: ZoomMark[] = [];
  for (const l of z.lenses) {
    if (l.from >= z.min && l.from <= z.max) marks.push({ value: l.from, lens: isLensKind(l.kind) ? l.kind : null });
  }
  if (!marks.some((m) => m.value === z.max)) marks.push({ value: z.max, lens: null });
  return marks.sort((a, b) => a.value - b.value);
}

export interface FocusSupport {
  tap: boolean;
  lock: boolean;
  /** Chave i18n do motivo quando algo está desabilitado; `null` = tudo disponível. */
  reasonKey: string | null;
}

/** Foco por lente ativa: sem `focus`, `tap=false` ou lente em `noFocusLenses` → desabilitado com motivo. */
export function focusSupport(caps: CameraControlsCaps, state: ControlsState | null): FocusSupport {
  const f = caps.focus;
  const lensBlocked = !!state && !!f && f.noFocusLenses.includes(state.lens);
  if (!f || lensBlocked || (!f.tap && !f.lock)) {
    return { tap: false, lock: false, reasonKey: "mobile.controls.focusUnsupported" };
  }
  return { tap: f.tap, lock: f.lock, reasonKey: f.tap && f.lock ? null : "mobile.controls.focusUnsupported" };
}

/** Texto do valor do zoom/EV sem depender do idioma além do separador decimal. */
export function formatNumber(value: number, lang: string, digits: number): string {
  return value.toLocaleString(lang, { minimumFractionDigits: digits, maximumFractionDigits: digits });
}
