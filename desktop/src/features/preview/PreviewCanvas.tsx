import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import {
  createTauriPreviewTransport,
  PreviewPlayer,
  setActivePreviewPlayer,
} from "@/lib/preview-player";

export function PreviewCanvas() {
  const { t } = useTranslation();
  const canvasRef = useRef<HTMLCanvasElement>(null);
  const [error, setError] = useState(false);

  useEffect(() => {
    const canvas = canvasRef.current;
    if (!canvas) return;
    let mounted = true;
    const showError = () => {
      if (!mounted) return;
      canvas.setAttribute("aria-busy", "false");
      setError(true);
    };
    const player = new PreviewPlayer(canvas, createTauriPreviewTransport(), undefined, showError);
    setActivePreviewPlayer(player);
    const syncVisibility = () => {
      if (document.visibilityState === "hidden") {
        void player.pause().catch(showError);
      } else {
        void player.resume().catch(showError);
      }
    };
    document.addEventListener("visibilitychange", syncVisibility);
    void player
      .start()
      .then(() => {
        if (document.visibilityState === "hidden") return player.pause();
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
      document.removeEventListener("visibilitychange", syncVisibility);
      setActivePreviewPlayer(null);
      void player.stop().catch(() => {});
    };
  }, []);

  return (
    <div className="relative h-full w-full" data-testid="preview-canvas">
      <canvas
        ref={canvasRef}
        role="img"
        aria-label={t("desktop.preview.canvasLabel")}
        aria-busy="true"
        data-testid="preview-image"
        className="block h-full w-full"
      />
      {error ? (
        <p
          role="status"
          className="absolute inset-x-4 bottom-4 rounded-md bg-black/75 px-3 py-2 text-center text-sm text-white"
        >
          {t("desktop.preview.unavailable")}
        </p>
      ) : null}
    </div>
  );
}
