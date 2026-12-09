import { vi } from "vitest";
import type { PreviewTransport } from "./preview-player";

export interface TestBitmap {
  marker: number;
  close: ReturnType<typeof vi.fn>;
}

export function deferred<T>() {
  let resolve!: (value: T) => void;
  let reject!: (reason?: unknown) => void;
  const promise = new Promise<T>((done, fail) => {
    resolve = done;
    reject = fail;
  });
  return { promise, resolve, reject };
}

export function makeBuffer(marker: number): ArrayBuffer {
  return Uint8Array.of(marker).buffer;
}

export function createCanvas() {
  const canvas = document.createElement("canvas");
  const drawn: number[] = [];
  const context = {
    setTransform: vi.fn(),
    clearRect: vi.fn(),
    drawImage: vi.fn((bitmap: TestBitmap) => drawn.push(bitmap.marker)),
    imageSmoothingEnabled: false,
    imageSmoothingQuality: "low" as ImageSmoothingQuality,
  };
  vi.spyOn(canvas, "getContext").mockReturnValue(context as unknown as CanvasRenderingContext2D);
  vi.spyOn(canvas, "getBoundingClientRect").mockReturnValue({
    x: 0,
    y: 0,
    width: 320,
    height: 180,
    top: 0,
    right: 320,
    bottom: 180,
    left: 0,
    toJSON: () => ({}),
  });
  return { canvas, context, drawn };
}

export function mockTransport() {
  let onFrame: ((buffer: ArrayBuffer, receivedAtUs?: number | null) => void) | null = null;
  const transport: PreviewTransport = {
    start: vi.fn(async (handler) => {
      onFrame = handler;
    }),
    pause: vi.fn(async () => undefined),
    resume: vi.fn(async () => undefined),
    stop: vi.fn(async () => undefined),
  };
  return {
    transport,
    send: (marker: number, receivedAtUs?: number | null) => {
      if (!onFrame) throw new Error("preview transport has not started");
      onFrame(makeBuffer(marker), receivedAtUs);
    },
  };
}

export async function bitmapFromBlob(source: Blob): Promise<TestBitmap> {
  const bytes = new Uint8Array(await source.arrayBuffer());
  const close = vi.fn();
  return {
    marker: bytes[0] ?? 0,
    close,
  };
}

export async function imageBitmapFromBlob(source: Blob): Promise<ImageBitmap> {
  return (await bitmapFromBlob(source)) as unknown as ImageBitmap;
}
