import { waitFor } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import {
  createCanvas,
  deferred,
  imageBitmapFromBlob,
  mockTransport,
  type TestBitmap,
} from "./preview-player.test-helpers";
import { PreviewPlayer } from "./preview-player";

/**
 * F3-T10 step 2 (unit): time from resume() to the first draw after a pause,
 * with a stub transport (the real Rust pump resume is covered by runtime
 * AT-3.06). Budget: < 200 ms.
 */

const RESUME_BUDGET_MS = 200;

describe("preview pause/resume timing (F3-T10, unit)", () => {
  it("draws the first frame in under 200 ms after the resume transport ack", async () => {
    const { canvas, context, drawn } = createCanvas();
    const drawnAt: number[] = [];
    const baseDrawImage = context.drawImage;
    context.drawImage = vi.fn((bitmap: TestBitmap): number => {
      baseDrawImage(bitmap);
      return drawnAt.push(performance.now());
    });
    const { transport, send } = mockTransport();
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);

    await player.start();
    send(1);
    await waitFor(() => expect(drawn).toEqual([1]));

    await player.pause();
    send(9); // arrives while paused: dropped, nothing is drawn
    await Promise.resolve();
    expect(drawn).toEqual([1]);

    const t0 = performance.now();
    let resolveResume!: () => void;
    const resumeAck = new Promise<void>((resolve) => {
      resolveResume = resolve;
    });
    vi.mocked(transport.resume).mockImplementationOnce(() => resumeAck);
    const resuming = player.resume();
    await waitFor(() => expect(transport.resume).toHaveBeenCalledOnce());
    send(8); // callbacks while the ACK is pending must not draw
    await Promise.resolve();
    expect(drawn).toEqual([1]); // no frame injected while the transport is pending
    resolveResume();
    await resuming;
    send(2);
    await waitFor(() => expect(drawn).toEqual([1, 2]));

    expect(transport.resume).toHaveBeenCalledOnce();
    expect(drawnAt[1]).toBeTypeOf("number");
    expect(drawnAt[1]! - t0).toBeLessThan(RESUME_BUDGET_MS);
    await player.stop();
  }, 5000);

  it("remains paused when resume is rejected", async () => {
    const { canvas, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);
    try {
      await player.start();
      await player.pause();
      vi.mocked(transport.resume).mockRejectedValueOnce(new Error("resume failed"));
      await expect(player.resume()).rejects.toThrow("resume failed");
      send(3);
      await Promise.resolve();
      expect(drawn).toEqual([]);
    } finally {
      await player.stop();
    }
  }, 5000);

  it("does not let a pending resume undo a concurrent pause", async () => {
    const { canvas, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);
    const resumeAck = deferred<void>();
    try {
      await player.start();
      await player.pause();
      vi.mocked(transport.resume).mockImplementationOnce(() => resumeAck.promise);
      const resuming = player.resume();
      await waitFor(() => expect(transport.resume).toHaveBeenCalledOnce());
      const pausing = player.pause();
      resumeAck.resolve();
      await Promise.all([resuming, pausing]);
      send(4);
      await Promise.resolve();
      expect(drawn).toEqual([]);
      expect(transport.pause).toHaveBeenCalledTimes(2);
    } finally {
      resumeAck.resolve();
      await player.stop();
    }
  }, 5000);

  it("does not let a pending resume undo stop", async () => {
    const { canvas, drawn } = createCanvas();
    const { transport, send } = mockTransport();
    const player = new PreviewPlayer(canvas, transport, imageBitmapFromBlob);
    const resumeAck = deferred<void>();
    let stopping: Promise<void> | null = null;
    try {
      await player.start();
      await player.pause();
      vi.mocked(transport.resume).mockImplementationOnce(() => resumeAck.promise);
      const resuming = player.resume();
      await waitFor(() => expect(transport.resume).toHaveBeenCalledOnce());
      stopping = player.stop();
      resumeAck.resolve();
      await Promise.all([resuming, stopping]);
      send(5);
      expect(drawn).toEqual([]);
      expect(transport.stop).toHaveBeenCalledOnce();
    } finally {
      resumeAck.resolve();
      await (stopping ?? player.stop());
    }
  }, 5000);
});
