import { describe, expect, it, vi } from "vitest";
import { waitFor } from "@testing-library/react";
import { PreviewPlayer, type PreviewTransport } from "./preview-player";
import { createCanvas, deferred, imageBitmapFromBlob } from "./preview-player.test-helpers";

describe("PreviewPlayer lifecycle", () => {
  it("ordena start/stop de instâncias para cleanup antigo não parar o preview novo", async () => {
    const startA = deferred<void>();
    const calls: string[] = [];
    const transportA: PreviewTransport = {
      start: vi.fn(async () => {
        calls.push("startA");
        await startA.promise;
      }),
      pause: vi.fn(async () => undefined),
      resume: vi.fn(async () => undefined),
      stop: vi.fn(async () => {
        calls.push("stopA");
      }),
    };
    const transportB: PreviewTransport = {
      start: vi.fn(async () => {
        calls.push("startB");
      }),
      pause: vi.fn(async () => undefined),
      resume: vi.fn(async () => undefined),
      stop: vi.fn(async () => undefined),
    };
    const playerA = new PreviewPlayer(createCanvas().canvas, transportA, imageBitmapFromBlob);
    const playerB = new PreviewPlayer(createCanvas().canvas, transportB, imageBitmapFromBlob);

    const startingA = playerA.start();
    const stoppingA = playerA.stop();
    const startingB = playerB.start();
    await Promise.resolve();
    expect(calls).toEqual(["startA"]);

    startA.resolve();
    await Promise.all([startingA, stoppingA, startingB]);
    expect(calls).toEqual(["startA", "stopA", "startB"]);
    await playerB.stop();
  });

  it("invalida decode pendente quando pausa e retoma antes de sua conclusão", async () => {
    const { canvas, drawn } = createCanvas();
    let onFrame: ((frame: ArrayBuffer) => void) | undefined;
    const transport: PreviewTransport = {
      start: vi.fn(async (handler) => {
        onFrame = handler;
      }),
      pause: vi.fn(async () => undefined),
      resume: vi.fn(async () => undefined),
      stop: vi.fn(async () => undefined),
    };
    const oldDecode = deferred<ImageBitmap>();
    const oldDecodeStarted = deferred<void>();
    const staleBitmap = { marker: 1, close: vi.fn() };
    const player = new PreviewPlayer(canvas, transport, async (blob) => {
      const marker = new Uint8Array(await blob.arrayBuffer())[0];
      if (marker === 1) {
        oldDecodeStarted.resolve();
        return (await oldDecode.promise) as unknown as ImageBitmap;
      }
      return {
        marker: marker ?? 0,
        close: vi.fn(),
      } as unknown as ImageBitmap;
    });

    await player.start();
    onFrame?.(Uint8Array.of(1).buffer);
    await oldDecodeStarted.promise;
    const pausing = player.pause();
    const resuming = player.resume();
    await Promise.all([pausing, resuming]);
    onFrame?.(Uint8Array.of(2).buffer);

    oldDecode.resolve(staleBitmap as unknown as ImageBitmap);
    await waitFor(() => expect(drawn).toEqual([2]));
    expect(staleBitmap.close).toHaveBeenCalledOnce();
    await player.stop();
  });

  it("serializa pause/resume feitos enquanto start ainda está pendente", async () => {
    const startup = deferred<void>();
    const calls: string[] = [];
    const transport: PreviewTransport = {
      start: vi.fn(async () => {
        calls.push("start");
        await startup.promise;
      }),
      pause: vi.fn(async () => {
        calls.push("pause");
      }),
      resume: vi.fn(async () => {
        calls.push("resume");
      }),
      stop: vi.fn(async () => {
        calls.push("stop");
      }),
    };
    const player = new PreviewPlayer(createCanvas().canvas, transport, imageBitmapFromBlob);

    const starting = player.start();
    const firstPause = player.pause();
    const resume = player.resume();
    const secondPause = player.pause();
    await Promise.resolve();
    expect(calls).toEqual(["start"]);

    startup.resolve();
    await Promise.all([starting, firstPause, resume, secondPause]);
    expect(calls).toEqual(["start", "pause", "resume", "pause"]);
    await player.stop();
    expect(calls).toEqual(["start", "pause", "resume", "pause", "stop"]);
  });

  it("libera a fila e permite start posterior após rejeição de comando", async () => {
    const calls: string[] = [];
    const failed = new PreviewPlayer(createCanvas().canvas, {
      start: vi.fn(async () => {
        calls.push("start-failed");
        throw new Error("start failed");
      }),
      pause: vi.fn(async () => undefined),
      resume: vi.fn(async () => undefined),
      stop: vi.fn(async () => {
        calls.push("stop-failed");
      }),
    });
    const next = new PreviewPlayer(createCanvas().canvas, {
      start: vi.fn(async () => {
        calls.push("start-next");
      }),
      pause: vi.fn(async () => undefined),
      resume: vi.fn(async () => undefined),
      stop: vi.fn(async () => undefined),
    });

    const failedStart = failed.start().catch(() => undefined);
    const failedStop = failed.stop();
    const nextStart = next.start();
    await Promise.all([failedStart, failedStop, nextStart]);
    expect(calls).toEqual(["start-failed", "stop-failed", "start-next"]);
    await next.stop();
  });
});
