// F10-T11: clique na prévia -> ponto no quadro codificado -> SET controls.focus.tap.
import { useCallback, useEffect, useRef, useState, type MouseEvent } from "react";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { tauri, type PreviewGeometry, type TauriClient } from "@/lib/tauri";
import type { AppStore } from "@/store";
import { useControlsView } from "@/features/camera/controls-view";
import { tapFocus } from "@/features/camera/controls-api";
import { displayToFrame, type DisplayGeometry } from "@/features/camera/controls-map";

/** Canvas de saída composto pelo Rust (`compose::OUTPUT_*`). */
export const OUTPUT_CANVAS = { w: 1920, h: 1080 } as const;
export const FOCUS_RING_MS = 700;

export interface FocusRing { x: number; y: number; id: number }

/**
 * O `<canvas>` é esticado (h-full w-full) sobre o canvas de saída: o elemento mostra
 * o canvas inteiro, sem barras. Por isso o clique vira coordenada de canvas por escala
 * direta; passar o retângulo do elemento ao `displayToFrame` (que assume contain)
 * erraria o ponto quando a proporção do elemento não for 16:9.
 */
export function clickToGeometry(
  rect: { width: number; height: number },
  px: number,
  py: number,
  g: PreviewGeometry,
): { px: number; py: number; geometry: DisplayGeometry } | null {
  if (rect.width <= 0 || rect.height <= 0) return null;
  return {
    px: (px / rect.width) * OUTPUT_CANVAS.w,
    py: (py / rect.height) * OUTPUT_CANVAS.h,
    geometry: {
      elW: OUTPUT_CANVAS.w,
      elH: OUTPUT_CANVAS.h,
      canvasW: OUTPUT_CANVAS.w,
      canvasH: OUTPUT_CANVAS.h,
      frameW: g.frameWidth,
      frameH: g.frameHeight,
      rotationTotal: g.rotationTotal,
      mirror: g.mirror,
      fit: g.cover ? "cover" : "contain",
    },
  };
}

export function useTapFocus(store: StoreApi<AppStore>, client: TauriClient = tauri) {
  const view = useControlsView(store);
  const active = useStore(store, (s) => s.connection.state === "connected");
  const enabled = active && view.canTapFocus;
  const [ring, setRing] = useState<FocusRing | null>(null);
  const timer = useRef<number | undefined>(undefined);
  const seq = useRef(0);
  useEffect(() => () => window.clearTimeout(timer.current), []);

  const onTap = useCallback(async (event: MouseEvent<HTMLElement>) => {
    if (!enabled) return;
    const rect = event.currentTarget.getBoundingClientRect();
    const host = event.currentTarget.parentElement?.getBoundingClientRect() ?? rect;
    const { clientX, clientY } = event;
    const px = clientX - rect.left;
    const py = clientY - rect.top;
    let geometry: PreviewGeometry | null;
    try {
      geometry = await client.invoke<PreviewGeometry | null>("get_preview_geometry");
    } catch {
      return;
    }
    if (!geometry) return;
    const mapped = clickToGeometry(rect, px, py, geometry);
    const point = mapped && displayToFrame(mapped.px, mapped.py, mapped.geometry);
    if (!point) return;
    seq.current += 1;
    setRing({ x: clientX - host.left, y: clientY - host.top, id: seq.current });
    window.clearTimeout(timer.current);
    timer.current = window.setTimeout(() => setRing(null), FOCUS_RING_MS);
    void tapFocus(point.x, point.y, store, client);
  }, [client, enabled, store]);

  return { onTap, ring, enabled };
}
