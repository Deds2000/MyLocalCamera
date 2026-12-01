import { Channel, invoke } from "@tauri-apps/api/core";

const QUEUE_CAPACITY = 4;
const TIMESTAMP_CAPACITY = 60;
const PREVIEW_WIDTH = 960;
const PREVIEW_HEIGHT = 540;

let transportCommandQueue: Promise<void> = Promise.resolve();

function enqueueTransportCommand(command: () => Promise<void>): Promise<void> {
  const result = transportCommandQueue.then(command);
  transportCommandQueue = result.catch(() => undefined);
  return result;
}

export interface PreviewTransport {
  start(onFrame: (buffer: ArrayBuffer) => void): Promise<void>;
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
  private readonly frames: (ArrayBuffer | null)[] = [null, null, null, null];
  private readonly drawTimes = new Float64Array(TIMESTAMP_CAPACITY);
  private readonly bitmapFactory: BitmapFactory;
  private context: CanvasRenderingContext2D | null = null;
  private resizeObserver: ResizeObserver | null = null;
  private startPromise: Promise<void> | null = null;
  private lastFrame: ArrayBuffer | null = null;
  private head = 0;
  private size = 0;
  private timestampHead = 0;
  private timestampCount = 0;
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
    const result: number[] = [];
    const first =
      (this.timestampHead - this.timestampCount + TIMESTAMP_CAPACITY) % TIMESTAMP_CAPACITY;
    for (let index = 0; index < this.timestampCount; index++) {
      result.push(this.drawTimes[(first + index) % TIMESTAMP_CAPACITY]!);
    }
    return result;
  }

  private readonly receiveFrame = (buffer: ArrayBuffer): void => {
    if (this.stopped) return;
    this.framesReceived++;
    this.bytesReceived += buffer.byteLength;
    if (this.paused || this.drawingBlocked) {
      this.framesDropped++;
      return;
    }
    if (this.size === QUEUE_CAPACITY) {
      this.frames[this.head] = null;
      this.head = (this.head + 1) % QUEUE_CAPACITY;
      this.size--;
      this.framesDropped++;
    }
    this.frames[(this.head + this.size) % QUEUE_CAPACITY] = buffer;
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
        const buffer = this.takeOldest();
        if (!buffer) break;
        try {
          await this.drawBuffer(buffer, false);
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
    buffer: ArrayBuffer,
    allowPaused: boolean,
    countFrame = true,
  ): Promise<void> {
    const token = ++this.renderToken;
    // createImageBitmap accepts Blob (not a raw ArrayBuffer), so this uses the
    // browser's binary Blob path instead of a JS byte-array or base64 conversion.
    const bitmap = await this.bitmapFactory(new Blob([buffer], { type: "image/jpeg" }));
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
      this.lastFrame = buffer;
      this.canvas.setAttribute("aria-busy", "false");
      if (countFrame) this.recordDraw(performance.now());
    } finally {
      bitmap.close();
    }
  }

  private recordDraw(timestamp: number): void {
    this.drawTimes[this.timestampHead] = timestamp;
    this.timestampHead = (this.timestampHead + 1) % TIMESTAMP_CAPACITY;
    this.timestampCount = Math.min(this.timestampCount + 1, TIMESTAMP_CAPACITY);
    this.framesDrawn++;
  }

  private takeOldest(): ArrayBuffer | null {
    if (this.size === 0) return null;
    const buffer = this.frames[this.head] ?? null;
    this.frames[this.head] = null;
    this.head = (this.head + 1) % QUEUE_CAPACITY;
    this.size--;
    return buffer;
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
      channel.onmessage = onFrame;
      return invoke("start_preview", { onFrame: channel });
    },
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
