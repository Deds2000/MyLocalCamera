import { Channel, invoke } from "@tauri-apps/api/core";

const QUEUE_CAPACITY = 4;
const TIMESTAMP_CAPACITY = 60;
const PREVIEW_WIDTH = 960;
const PREVIEW_HEIGHT = 540;
const FRAME_HEADER_BYTES = 12;
const FRAME_HEADER_MAGIC = 0x4c_43_46_33;
const NO_RECEIVE_TIMESTAMP = 0xffff_ffff_ffff_ffffn;

let transportCommandQueue: Promise<void> = Promise.resolve();

export interface PreviewDrawStatsInput {
  timestamps: number[];
  receiveToCanvasUs: number[];
  clockUncertaintyUs: number[];
}

type PreviewFrameHandler = (
  buffer: ArrayBuffer,
  receivedAtUs?: number | null,
  byteOffset?: number,
) => void;

interface QueuedFrame {
  buffer: ArrayBuffer;
  byteOffset: number;
  byteLength: number;
  receivedAtUs: number | null;
}

function enqueueTransportCommand(command: () => Promise<void>): Promise<void> {
  const result = transportCommandQueue.then(command);
  transportCommandQueue = result.catch(() => undefined);
  return result;
}

export interface PreviewTransport {
  start(onFrame: PreviewFrameHandler): Promise<void>;
  getClockReference?(): Promise<number>;
  pause(): Promise<void>;
  resume(): Promise<void>;
  stop(): Promise<void>;
}

export interface PreviewMetrics {
  fps: number;
  framesReceived: number;
  framesDrawn: number;
  framesDropped: number;
  queuedFrames: number;
  bytesReceived: number;
  lastDrawTimestamp: number | null;
}

type BitmapFactory = (source: Blob) => Promise<ImageBitmap>;

export class PreviewPlayer {
  private readonly frames: (QueuedFrame | null)[] = [null, null, null, null];
  private readonly drawTimes = new Float64Array(TIMESTAMP_CAPACITY);
  private readonly receiveToCanvasTimes = new Float64Array(TIMESTAMP_CAPACITY);
  private readonly clockUncertaintyTimes = new Float64Array(TIMESTAMP_CAPACITY);
  private readonly bitmapFactory: BitmapFactory;
  private context: CanvasRenderingContext2D | null = null;
  private resizeObserver: ResizeObserver | null = null;
  private startPromise: Promise<void> | null = null;
  private lastFrame: QueuedFrame | null = null;
  private head = 0;
  private size = 0;
  private timestampHead = 0;
  private timestampCount = 0;
  private receiveToCanvasHead = 0;
  private receiveToCanvasCount = 0;
  private framesReceived = 0;
  private framesDrawn = 0;
  private framesDropped = 0;
  private bytesReceived = 0;
  private renderToken = 0;
  private busy = false;
  private paused = false;
  private drawingBlocked = false;
  private resumePending = false;
  private commandRevision = 0;
  private stopped = true;
  private clockOffsetMs: number | null = null;
  private clockUncertaintyUs: number | null = null;
  private clockCalibratedAt: number | null = null;
  private clockSyncTimer: number | null = null;
  private clockCalibrationPending = false;

  constructor(
    private readonly canvas: HTMLCanvasElement,
    private readonly transport: PreviewTransport,
    bitmapFactory: BitmapFactory = (source) => createImageBitmap(source),
    private readonly onError?: () => void,
  ) {
    this.bitmapFactory = bitmapFactory;
  }

  async start(): Promise<void> {
    if (this.startPromise) return this.startPromise;
    this.stopped = false;
    this.context = this.canvas.getContext("2d");
    this.resizeObserver =
      typeof ResizeObserver === "undefined" ? null : new ResizeObserver(this.resize);
    this.resizeObserver?.observe(this.canvas);
    window.addEventListener("resize", this.resize);
    this.syncCanvasSize();
    this.startPromise = enqueueTransportCommand(() => this.transport.start(this.receiveFrame));
    await this.startPromise;
    if (!this.stopped && this.transport.getClockReference && this.clockSyncTimer === null) {
      void this.calibrateClock();
      this.clockSyncTimer = window.setInterval(() => void this.calibrateClock(), 60_000);
    }
  }

  async pause(): Promise<void> {
    if (this.stopped || (this.paused && !this.resumePending)) return;
    this.commandRevision++;
    this.resumePending = false;
    this.paused = true;
    this.renderToken++;
    this.clearQueue();
    await enqueueTransportCommand(() => this.transport.pause());
  }

  async resume(): Promise<void> {
    if (this.stopped || !this.paused) return;
    if (this.resumePending) return;
    const revision = ++this.commandRevision;
    this.resumePending = true;
    try {
      await enqueueTransportCommand(() => this.transport.resume());
      if (this.stopped || revision !== this.commandRevision) return;
      this.paused = false;
      this.scheduleDraw();
    } finally {
      if (revision === this.commandRevision) this.resumePending = false;
    }
  }

  reportError(): void {
    this.onError?.();
  }

  setDrawingBlocked(blocked: boolean): void {
    if (this.stopped || this.drawingBlocked === blocked) return;
    this.drawingBlocked = blocked;
    if (blocked) {
      this.renderToken++;
      this.clearQueue();
    } else {
      this.scheduleDraw();
    }
  }

  async stop(): Promise<void> {
    if (this.stopped) return;
    this.stopped = true;
    this.commandRevision++;
    this.resumePending = false;
    this.paused = false;
    this.renderToken++;
    this.clearQueue();
    this.resizeObserver?.disconnect();
    this.resizeObserver = null;
    if (this.clockSyncTimer !== null) {
      window.clearInterval(this.clockSyncTimer);
      this.clockSyncTimer = null;
    }
    window.removeEventListener("resize", this.resize);
    // Enqueue stop immediately. The module-wide command queue orders it after
    // this player's pending start and before a subsequent player's start.
    await enqueueTransportCommand(() => this.transport.stop());
    this.startPromise = null;
    this.lastFrame = null;
  }

  getMetrics(): PreviewMetrics {
    const oldestIndex =
      (this.timestampHead - this.timestampCount + TIMESTAMP_CAPACITY) % TIMESTAMP_CAPACITY;
    const newestIndex = (this.timestampHead - 1 + TIMESTAMP_CAPACITY) % TIMESTAMP_CAPACITY;
    const elapsed =
      this.timestampCount > 1 ? this.drawTimes[newestIndex]! - this.drawTimes[oldestIndex]! : 0;
    return {
      fps: elapsed > 0 ? ((this.timestampCount - 1) * 1000) / elapsed : 0,
      framesReceived: this.framesReceived,
      framesDrawn: this.framesDrawn,
      framesDropped: this.framesDropped,
      queuedFrames: this.size,
      bytesReceived: this.bytesReceived,
      lastDrawTimestamp: this.timestampCount > 0 ? (this.drawTimes[newestIndex] ?? null) : null,
    };
  }

  getDrawTimestamps(): number[] {
    return this.readRing(this.drawTimes, this.timestampHead, this.timestampCount);
  }

  getDrawStatsInput(): PreviewDrawStatsInput {
    return {
      timestamps: this.getDrawTimestamps(),
      receiveToCanvasUs: this.readRing(
        this.receiveToCanvasTimes,
        this.receiveToCanvasHead,
        this.receiveToCanvasCount,
      ),
      clockUncertaintyUs: this.readRing(
        this.clockUncertaintyTimes,
        this.receiveToCanvasHead,
        this.receiveToCanvasCount,
      ),
    };
  }

  private readRing(values: Float64Array, head: number, count: number): number[] {
    const result: number[] = [];
    const first = (head - count + TIMESTAMP_CAPACITY) % TIMESTAMP_CAPACITY;
    for (let index = 0; index < count; index++) {
      result.push(values[(first + index) % TIMESTAMP_CAPACITY]!);
    }
    return result;
  }

  private readonly receiveFrame: PreviewFrameHandler = (
    buffer,
    receivedAtUs = null,
    byteOffset = 0,
  ): void => {
    if (this.stopped) return;
    this.framesReceived++;
    if (byteOffset < 0 || byteOffset > buffer.byteLength) {
      this.onError?.();
      return;
    }
    const byteLength = buffer.byteLength - byteOffset;
    if (byteLength <= 0) {
      this.onError?.();
      return;
    }
    this.bytesReceived += byteLength;
    if (this.paused || this.drawingBlocked) {
      this.framesDropped++;
      return;
    }
    const frame: QueuedFrame = {
      buffer,
      byteOffset,
      byteLength,
      receivedAtUs,
    };
    if (this.size === QUEUE_CAPACITY) {
      this.frames[this.head] = null;
      this.head = (this.head + 1) % QUEUE_CAPACITY;
      this.size--;
      this.framesDropped++;
    }
    this.frames[(this.head + this.size) % QUEUE_CAPACITY] = frame;
    this.size++;
    this.scheduleDraw();
  };

  private readonly resize = (): void => {
    if (!this.canvasSizeChanged() || !this.lastFrame || this.stopped || this.busy || this.drawingBlocked) return;
    void this.drawBuffer(this.lastFrame, true, false).catch(() => {
      if (!this.stopped) this.onError?.();
    });
  };

  private canvasDimensions(): { width: number; height: number } {
    const rect = this.canvas.getBoundingClientRect();
    const cssWidth = Math.max(1, rect.width || PREVIEW_WIDTH);
    const cssHeight = Math.max(1, rect.height || PREVIEW_HEIGHT);
    const dpr = window.devicePixelRatio || 1;
    return {
      width: Math.max(1, Math.round(cssWidth * dpr)),
      height: Math.max(1, Math.round(cssHeight * dpr)),
    };
  }

  private canvasSizeChanged(): boolean {
    const { width, height } = this.canvasDimensions();
    return this.canvas.width !== width || this.canvas.height !== height;
  }

  private syncCanvasSize(): void {
    const { width, height } = this.canvasDimensions();
    if (this.canvas.width === width && this.canvas.height === height) return;
    this.canvas.width = width;
    this.canvas.height = height;
  }

  private scheduleDraw(): void {
    if (!this.busy && !this.paused && !this.stopped) void this.drain();
  }

  private async drain(): Promise<void> {
    this.busy = true;
    try {
      while (!this.paused && !this.stopped && !this.drawingBlocked) {
        const frame = this.takeOldest();
        if (!frame) break;
        try {
          await this.drawBuffer(frame, false);
        } catch {
          if (!this.stopped) this.onError?.();
        }
      }
    } finally {
      this.busy = false;
      if (this.size > 0) this.scheduleDraw();
    }
  }

  private async drawBuffer(
    frame: QueuedFrame,
    allowPaused: boolean,
    countFrame = true,
  ): Promise<void> {
    const token = ++this.renderToken;
    const jpeg = new Uint8Array(frame.buffer, frame.byteOffset, frame.byteLength);
    const bitmap = await this.bitmapFactory(new Blob([jpeg], { type: "image/jpeg" }));
    try {
      if (this.stopped || this.drawingBlocked || (!allowPaused && this.paused) || token !== this.renderToken) {
        return;
      }
      const rect = this.canvas.getBoundingClientRect();
      const cssWidth = Math.max(1, rect.width || PREVIEW_WIDTH);
      const cssHeight = Math.max(1, rect.height || PREVIEW_HEIGHT);
      const dpr = window.devicePixelRatio || 1;
      this.syncCanvasSize();
      const context = this.context;
      if (!context) throw new Error("2D canvas context is unavailable");
      context.setTransform(dpr, 0, 0, dpr, 0, 0);
      context.imageSmoothingEnabled = true;
      context.imageSmoothingQuality = "high";
      context.drawImage(bitmap, 0, 0, cssWidth, cssHeight);
      this.lastFrame = frame;
      this.canvas.setAttribute("aria-busy", "false");
      if (countFrame) this.recordDraw(performance.now(), frame.receivedAtUs);
    } finally {
      bitmap.close();
    }
  }

  private recordDraw(timestamp: number, receivedAtUs: number | null): void {
    this.drawTimes[this.timestampHead] = timestamp;
    this.timestampHead = (this.timestampHead + 1) % TIMESTAMP_CAPACITY;
    this.timestampCount = Math.min(this.timestampCount + 1, TIMESTAMP_CAPACITY);
    this.framesDrawn++;
    if (
      receivedAtUs === null
      || this.clockOffsetMs === null
      || this.clockUncertaintyUs === null
      || this.clockCalibratedAt === null
      || timestamp - this.clockCalibratedAt > 120_000
    ) {
      return;
    }
    const drawAtRustUs = Math.round((timestamp + this.clockOffsetMs) * 1_000);
    const elapsedUs = drawAtRustUs - receivedAtUs;
    if (!Number.isSafeInteger(elapsedUs) || elapsedUs < 0) return;
    this.receiveToCanvasTimes[this.receiveToCanvasHead] = elapsedUs;
    this.clockUncertaintyTimes[this.receiveToCanvasHead] = this.clockUncertaintyUs;
    this.receiveToCanvasHead = (this.receiveToCanvasHead + 1) % TIMESTAMP_CAPACITY;
    this.receiveToCanvasCount = Math.min(this.receiveToCanvasCount + 1, TIMESTAMP_CAPACITY);
  }

  private async calibrateClock(): Promise<void> {
    const getClockReference = this.transport.getClockReference;
    if (!getClockReference || this.clockCalibrationPending) return;

    this.clockCalibrationPending = true;
    let best: { roundTripMs: number; offsetMs: number; calibratedAt: number } | null = null;
    try {
      for (let sample = 0; sample < 5; sample++) {
        const before = performance.now();
        try {
          const rustTimeUs = await getClockReference();
          const after = performance.now();
          if (!Number.isSafeInteger(rustTimeUs) || rustTimeUs < 0 || after < before) continue;
          const roundTripMs = after - before;
          if (!best || roundTripMs < best.roundTripMs) {
            best = {
              roundTripMs,
              offsetMs: rustTimeUs / 1_000 - (before + after) / 2,
              calibratedAt: after,
            };
          }
        } catch {
          if (!best) {
            this.clockOffsetMs = null;
            this.clockUncertaintyUs = null;
            this.clockCalibratedAt = null;
          }
          break;
        }
      }
      if (best) {
        this.clockOffsetMs = best.offsetMs;
        this.clockUncertaintyUs = Math.ceil(best.roundTripMs * 500);
        this.clockCalibratedAt = best.calibratedAt;
      }
    } finally {
      this.clockCalibrationPending = false;
    }
  }

  private takeOldest(): QueuedFrame | null {
    if (this.size === 0) return null;
    const frame = this.frames[this.head] ?? null;
    this.frames[this.head] = null;
    this.head = (this.head + 1) % QUEUE_CAPACITY;
    this.size--;
    return frame;
  }

  private clearQueue(): void {
    this.framesDropped += this.size;
    this.frames.fill(null);
    this.head = 0;
    this.size = 0;
  }
}

let activePlayer: PreviewPlayer | null = null;

export function setActivePreviewPlayer(player: PreviewPlayer | null): void {
  activePlayer = player;
}

export function getActivePreviewDrawStatsInput(): PreviewDrawStatsInput {
  return activePlayer?.getDrawStatsInput() ?? {
    timestamps: [],
    receiveToCanvasUs: [],
    clockUncertaintyUs: [],
  };
}

export function readPreviewFrameHeader(
  buffer: ArrayBuffer,
): { receivedAtUs: number | null; byteOffset: number } {
  if (buffer.byteLength < FRAME_HEADER_BYTES) return { receivedAtUs: null, byteOffset: 0 };
  const view = new DataView(buffer);
  if (view.getUint32(0, false) !== FRAME_HEADER_MAGIC) {
    return { receivedAtUs: null, byteOffset: 0 };
  }
  const receivedAtUs = view.getBigUint64(4, true);
  return {
    receivedAtUs:
      receivedAtUs === NO_RECEIVE_TIMESTAMP || receivedAtUs > BigInt(Number.MAX_SAFE_INTEGER)
        ? null
        : Number(receivedAtUs),
    byteOffset: FRAME_HEADER_BYTES,
  };
}

export function pauseActivePreview(): Promise<void> {
  return activePlayer?.pause() ?? Promise.resolve();
}

export function resumeActivePreview(): Promise<void> {
  return activePlayer?.resume() ?? Promise.resolve();
}

export function reportActivePreviewError(): void {
  activePlayer?.reportError();
}

export function createTauriPreviewTransport(): PreviewTransport {
  let channel: Channel<ArrayBuffer> | null = null;
  return {
    start(onFrame) {
      channel = new Channel<ArrayBuffer>();
      channel.onmessage = (buffer) => {
        const { receivedAtUs, byteOffset } = readPreviewFrameHeader(buffer);
        onFrame(buffer, receivedAtUs, byteOffset);
      };
      return invoke("start_preview", { onFrame: channel });
    },
    getClockReference: () => invoke<number>("get_preview_clock"),
    pause: () => (channel ? invoke("pause_preview") : Promise.resolve()),
    resume: () => (channel ? invoke("resume_preview") : Promise.resolve()),
    async stop() {
      if (!channel) return;
      try {
        await invoke("stop_preview");
      } finally {
        channel = null;
      }
    },
  };
}
