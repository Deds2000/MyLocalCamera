import { useEffect, useLayoutEffect, useRef, type MouseEvent, type ReactNode } from "react";
import { useTranslation } from "react-i18next";
import {
  createTauriPreviewTransport,
  PreviewPlayer,
  setActivePreviewPlayer,
} from "@/lib/preview-player";

interface PreviewCanvasProps {
  fullscreen?: boolean;
  reconnecting?: boolean;
  onError?: () => void;
  /** F10-T11: clique no canvas (foco por toque); o pai decide se vale. */
  onTap?: (event: MouseEvent<HTMLCanvasElement>) => void;
  tapEnabled?: boolean;
  children?: ReactNode;
}

export function PreviewCanvas({ fullscreen = false, reconnecting = false, onError, onTap, tapEnabled = false, children }: PreviewCanvasProps) {
  const { t } = useTranslation();
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const playerRef = useRef<PreviewPlayer | null>(null);
  const reconnectingRef = useRef(reconnecting);

  useLayoutEffect(() => {
    reconnectingRef.current = reconnecting;
    playerRef.current?.setDrawingBlocked(reconnecting);
  }, [reconnecting]);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    let mounted = true;
    const showError = () => {
      if (!mounted) return;
      canvas.setAttribute("aria-busy", "false");
      onError?.();
    };
    const player = new PreviewPlayer(canvas, createTauriPreviewTransport(), undefined, showError);
    playerRef.current = player;
    setActivePreviewPlayer(player);
    const start = player.start();
    player.setDrawingBlocked(reconnectingRef.current);
    void start
      .then(() => {
        if (document.visibilityState === "hidden") {
          return player.pause();
        }
      })
      .catch(showError);

    const metricsTimer = window.setInterval(() => {
      const metrics = player.getMetrics();
      canvas.dataset.previewFps = metrics.fps.toFixed(1);
      canvas.dataset.previewFrames = String(metrics.framesDrawn);
      canvas.dataset.previewDrops = String(metrics.framesDropped);
      canvas.dataset.previewBytes = String(metrics.bytesReceived);
    }, 1000);

    return () => {
      mounted = false;
      window.clearInterval(metricsTimer);
      setActivePreviewPlayer(null);
      playerRef.current = null;
      void player.stop().catch(() => {
        console.warn("PREVIEW_STOP_FAILED");
      });
    };
  }, [onError]);

  return (
    <div
      data-testid="preview-canvas"
      className={`relative h-full w-full ${fullscreen ? "grid place-items-center [container-type:size]" : ""}`}
    >
      <canvas
        ref={canvasRef}
        role="img"
        aria-label={t("desktop.preview.canvasLabel")}
        aria-busy="true"
        data-testid="preview-image"
        onClick={onTap}
        className={`block ${tapEnabled ? "cursor-crosshair " : ""}${fullscreen ? "aspect-video w-[min(100cqw,177.7778cqh)]" : "h-full w-full"}`}
      />
      {children}
    </div>
  );
}
