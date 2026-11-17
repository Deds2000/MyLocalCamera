import { waitFor } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { PreviewPlayer, type PreviewTransport } from "./preview-player";
import {
  bitmapFromBlob,
  createCanvas,
  deferred,
  type TestBitmap,
} from "./preview-player.test-helpers";

describe("PreviewPlayer slow consumer", () => {
  it("mantém a main thread responsiva e limita a fila a quatro durante decode estrangulado", async () => {
    const { canvas, context, drawn } = createCanvas();
    let onFrame: ((frame: ArrayBuffer) => void) | undefined;
    const transport: PreviewTransport = {
      start: vi.fn(async (handler) => {
        onFrame = handler;
      }),
      pause: vi.fn(async () => undefined),
      resume: vi.fn(async () => undefined),
      stop: vi.fn(async () => undefined),
    };
    const bitmapGate = deferred<TestBitmap>();
    const decodeStarted = deferred<void>();
    const bitmaps: TestBitmap[] = [];
    let decodeIndex = 0;
    const player = new PreviewPlayer(canvas, transport, async (blob) => {
      const index = decodeIndex++;
      const bitmap = await bitmapFromBlob(blob);
      bitmaps.push(bitmap);
      if (index === 0) {
        decodeStarted.resolve();
        return (await bitmapGate.promise) as unknown as ImageBitmap;
      }
      return bitmap as unknown as ImageBitmap;
    });

    try {
      await player.start();
      onFrame?.(Uint8Array.of(0).buffer);
      await decodeStarted.promise;

      let queuePeak = 0;
      const enqueueStarted = performance.now();
      for (let marker = 1; marker <= 500; marker++) {
        onFrame?.(Uint8Array.of(marker & 0xff).buffer);
        const metrics = player.getMetrics();
        queuePeak = Math.max(queuePeak, metrics.queuedFrames);
      }
      const enqueueMs = performance.now() - enqueueStarted;
      const enqueueTaskStarted = performance.now();
      await new Promise<void>((resolve) => setTimeout(resolve, 0));
      const taskResponseMs = performance.now() - enqueueTaskStarted;
      const metricsWhileBlocked = player.getMetrics();
      const drops = metricsWhileBlocked.framesDropped;

      expect(enqueueMs).toBeLessThan(200);
      expect(taskResponseMs).toBeLessThan(200);
      expect(metricsWhileBlocked.queuedFrames).toBeLessThanOrEqual(4);
      expect(queuePeak).toBe(4);
      expect(drops).toBe(496);
      expect(metricsWhileBlocked.framesDrawn).toBe(0);
      expect(drawn).toEqual([]);
      expect(context.drawImage).not.toHaveBeenCalled();
      console.info("[FT-3.06 slow preview]", {
        enqueueMs,
        taskResponseMs,
        drops,
        queuePeak,
      });

      bitmapGate.resolve(bitmaps[0]!);
      await waitFor(() => expect(drawn).toEqual([0, 241, 242, 243, 244]), { timeout: 2_000 });
      expect(bitmaps).toHaveLength(5);
      expect(bitmaps.every((bitmap) => bitmap.close.mock.calls.length === 1)).toBe(true);
    } finally {
      if (bitmaps[0]) bitmapGate.resolve(bitmaps[0]);
      await player.stop();
    }
  }, 8_000);
});
