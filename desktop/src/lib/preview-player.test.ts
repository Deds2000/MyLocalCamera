import { waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  bitmapFromBlob,
  createCanvas,
  deferred,
  imageBitmapFromBlob,
  mockTransport,
  type TestBitmap,
} from "./preview-player.test-helpers";
import { PreviewPlayer, readPreviewFrameHeader } from "./preview-player";

describe("PreviewPlayer", () => {
  let originalDpr: number;

  beforeEach(() => {
    originalDpr = window.devicePixelRatio;
    Object.defineProperty(window, "devicePixelRatio", {
      configurable: true,
      value: 2,
    });
  });

  afterEach(() => {
    Object.defineProperty(window, "devicePixelRatio", {
      configurable: true,
      value: originalDpr,
    });
  });

  it("parses the Rust receipt timestamp without copying the JPEG payload", () => {
    const buffer = new ArrayBuffer(14);
    new Uint8Array(buffer).set([0x4c, 0x43, 0x46, 0x33]);
    new DataView(buffer).setBigUint64(4, BigInt(123_456), true);

    expect(readPreviewFrameHeader(buffer)).toEqual({ receivedAtUs: 123_456, byteOffset: 12 });
    expect(new Uint8Array(buffer, 12)).toEqual(Uint8Array.of(0, 0));
  });

  it("calibrates the WebView clock and correlates latency for that frame", async () => {
    const { canvas, context } = createCanvas();
    const { transport, send } = mockTransport();
    transport.getClockReference = vi.fn(async () => 104_500);
    vi.spyOn(performance, "now")
      .mockReturnValueOnce(100)
      .mockReturnValueOnce(101)
      .mockReturnValueOnce(200)
      .mockReturnValueOnce(202)
      .mockReturnValueOnce(300)
      .mockReturnValueOnce(303)
      .mockReturnValueOnce(400)
      .mockReturnValueOnce(404)
      .mockReturnValueOnce(500)
      .mockReturnValueOnce(505)
      .mockReturnValueOnce(150);
    const drew = deferred<void>();
    context.drawImage.mockImplementation(() => {
      drew.resolve();
      return 0;
    });
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);

    await player.start();
    send(42, 100_000);
    await drew.promise;
    await Promise.resolve();

    expect(player.getDrawStatsInput().receiveToCanvasUs).toEqual([54_000]);
    expect(player.getDrawStatsInput().clockUncertaintyUs).toEqual([500]);
    await player.stop();
  });

  it("limita a fila, descarta o mais antigo e fecha cada bitmap", async () => {
    const { canvas, context, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const firstDecode = deferred<void>();
    const firstStarted = deferred<void>();
    const bitmaps: TestBitmap[] = [];
    let created = 0;
    const player = new PreviewPlayer(canvas, transport, async (blob) => {
      const bitmap = await bitmapFromBlob(blob);
      bitmaps.push(bitmap);
      if (created++ === 0) {
        firstStarted.resolve();
        await firstDecode.promise;
      }
      return bitmap as unknown as ImageBitmap;
    });

    await player.start();
    expect(canvas.width).toBe(640);
    expect(canvas.height).toBe(360);
    send(1);
    await firstStarted.promise;
    for (const marker of [2, 3, 4, 5, 6]) send(marker);

    expect(player.getMetrics().queuedFrames).toBe(4);
    expect(player.getMetrics().framesDropped).toBe(1);
    firstDecode.resolve();
    await waitFor(() => expect(drawn).toEqual([1, 3, 4, 5, 6]));
    expect(context.setTransform).toHaveBeenCalledWith(2, 0, 0, 2, 0, 0);
    expect(bitmaps).toHaveLength(5);
    expect(bitmaps.every((bitmap) => bitmap.close.mock.calls.length === 1)).toBe(true);
    await player.stop();
  });

  it("pausa sem limpar o último quadro e retoma no próximo recebido", async () => {
    const { canvas, context, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);

    await player.start();
    send(10);
    await waitFor(() => expect(drawn).toEqual([10]));
    await player.pause();
    send(11);
    await Promise.resolve();
    expect(drawn).toEqual([10]);
    expect(context.drawImage).toHaveBeenCalledTimes(1);
    expect(player.getMetrics().framesDropped).toBe(1);

    await player.resume();
    send(12);
    await waitFor(() => expect(drawn).toEqual([10, 12]));
    expect(transport.pause).toHaveBeenCalledOnce();
    expect(transport.resume).toHaveBeenCalledOnce();
    await player.stop();
  });

  it("fecha um bitmap cujo decode termina depois do stop", async () => {
    const { canvas, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const decode = deferred<TestBitmap>();
    const started = deferred<void>();
    const bitmap: TestBitmap = {
      marker: 20,
      close: vi.fn(),
    };
    const player = new PreviewPlayer(canvas, transport, async () => {
      started.resolve();
      return (await decode.promise) as unknown as ImageBitmap;
    });

    await player.start();
    send(20);
    await started.promise;
    const stopping = player.stop();
    decode.resolve(bitmap);
    await stopping;
    expect(drawn).toEqual([]);
    expect(bitmap.close).toHaveBeenCalledOnce();
    expect(transport.stop).toHaveBeenCalledOnce();
  });

  it("aplica o resize só quando o bitmap está pronto e não conta replay como frame", async () => {
    const { canvas, context, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const replay = deferred<TestBitmap>();
    const replayStarted = deferred<void>();
    let factoryCalls = 0;
    const player = new PreviewPlayer(canvas, transport, async (blob) => {
      if (factoryCalls++ === 1) {
        replayStarted.resolve();
        return (await replay.promise) as unknown as ImageBitmap;
      }
      return imageBitmapFromBlob(blob);
    });

    await player.start();
    send(30);
    await waitFor(() => expect(drawn).toEqual([30]));
    await player.pause();
    const resizedRect = {
      x: 0,
      y: 0,
      width: 400,
      height: 225,
      top: 0,
      right: 400,
      bottom: 225,
      left: 0,
      toJSON: () => ({}),
    };
    vi.spyOn(canvas, "getBoundingClientRect").mockReturnValue(resizedRect);

    window.dispatchEvent(new Event("resize"));
    await replayStarted.promise;
    expect(canvas.width).toBe(640);
    expect(canvas.height).toBe(360);

    const replayBitmap: TestBitmap = { marker: 30, close: vi.fn() };
    replay.resolve(replayBitmap);
    await waitFor(() => expect(context.drawImage).toHaveBeenCalledTimes(2));
    expect(canvas.width).toBe(800);
    expect(canvas.height).toBe(450);
    expect(player.getMetrics().framesDrawn).toBe(1);
    expect(player.getDrawTimestamps()).toHaveLength(1);
    expect(replayBitmap.close).toHaveBeenCalledOnce();
    await player.stop();
  });

  it("notifica erro se o replay de resize falha sem deixar rejeição não tratada", async () => {
    const { canvas, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const failedReplay = deferred<ImageBitmap>();
    const stoppedReplay = deferred<ImageBitmap>();
    const replayStarted = [deferred<void>(), deferred<void>()];
    const onError = vi.fn();
    let factoryCalls = 0;
    const player = new PreviewPlayer(
      canvas,
      transport,
      async (blob) => {
        if (factoryCalls > 0) {
          const replayIndex = factoryCalls - 1;
          factoryCalls++;
          replayStarted[replayIndex]?.resolve();
          return replayIndex === 0 ? failedReplay.promise : stoppedReplay.promise;
        }
        factoryCalls++;
        return imageBitmapFromBlob(blob);
      },
      onError,
    );

    await player.start();
    send(31);
    await waitFor(() => expect(drawn).toEqual([31]));
    vi.spyOn(canvas, "getBoundingClientRect").mockReturnValue({
      x: 0,
      y: 0,
      width: 400,
      height: 225,
      top: 0,
      right: 400,
      bottom: 225,
      left: 0,
      toJSON: () => ({}),
    });

    window.dispatchEvent(new Event("resize"));
    await replayStarted[0]!.promise;
    failedReplay.reject(new Error("decode failed"));
    await waitFor(() => expect(onError).toHaveBeenCalledOnce());

    window.dispatchEvent(new Event("resize"));
    await replayStarted[1]!.promise;
    const stopping = player.stop();
    stoppedReplay.reject(new Error("decode failed after stop"));
    await stopping;
    await stoppedReplay.promise.catch(() => undefined);
    expect(onError).toHaveBeenCalledOnce();
  });
});
