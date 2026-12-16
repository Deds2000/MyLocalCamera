// F7-T03 — Prévia da câmera na tela Transmitindo (ui/mobile.md §3.8).
//
// O vídeo é uma view nativa sobre a WebView; aqui só há o cabeçalho (rótulo +
// botão Esconder/Mostrar), o marcador que ocupa o espaço restante e a ponte:
// o retângulo do marcador (CSS × devicePixelRatio) vai ao plugin
// (`setPreviewRect`) e `hidePreview` roda ao esconder/desmontar. O estado
// Esconder/Mostrar fica no armazenamento local do WebView (padrão: mostrar).

import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Eye, EyeOff } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useApp } from "@/state/AppProvider";

const STORAGE_KEY = "lc.preview.hidden";

function readHidden(): boolean {
  try {
    return window.localStorage.getItem(STORAGE_KEY) === "1";
  } catch {
    return false;
  }
}

function writeHidden(hidden: boolean): void {
  try {
    window.localStorage.setItem(STORAGE_KEY, hidden ? "1" : "0");
  } catch {
    // Sem armazenamento: a escolha vale só até desmontar a tela.
  }
}

interface CameraPreviewProps {
  /** Espelho da câmera ativa (o mesmo estado do botão Espelho). */
  mirror: boolean;
  /** Giro do usuário da câmera ativa (0/90/180/270) — o mesmo do botão Girar e do PC. */
  rotation: number;
  /** `false` (ex.: reconectando) esconde a view nativa para não cobrir a sobreposição. */
  active: boolean;
}

export function CameraPreview({ mirror, rotation, active }: CameraPreviewProps) {
  const { t } = useTranslation();
  const { localCamera } = useApp();
  const [hidden, setHidden] = useState(readHidden);
  const [unavailable, setUnavailable] = useState(false);
  const markerRef = useRef<HTMLDivElement>(null);
  const lastRect = useRef("");
  const visible = active && !hidden && !unavailable;

  const report = useCallback(() => {
    const el = markerRef.current;
    if (!localCamera?.setPreviewRect || !el || !visible) return;
    const r = el.getBoundingClientRect();
    const k = window.devicePixelRatio || 1;
    const rect = {
      x: Math.round(r.left * k),
      y: Math.round(r.top * k),
      width: Math.round(r.width * k),
      height: Math.round(r.height * k),
    };
    const key = `${rect.x},${rect.y},${rect.width},${rect.height}`;
    if (key === lastRect.current) return;
    lastRect.current = key;
    localCamera
      .setPreviewRect(rect)
      .then((res) => {
        if (res && res.available === false) setUnavailable(true);
      })
      .catch(() => {
        lastRect.current = ""; // falhou: a próxima passada tenta de novo
      });
  }, [localCamera, visible]);

  // Reporta após cada render (um banner acima desloca o marcador sem mudar o tamanho).
  useLayoutEffect(() => {
    report();
  });

  useEffect(() => {
    if (!visible) return;
    const el = markerRef.current;
    const observer = typeof ResizeObserver !== "undefined" && el ? new ResizeObserver(report) : null;
    if (el) observer?.observe(el);
    // Reenvio periódico (idempotente no nativo): cobre view perdida/recriada e layout tardio.
    const timer = window.setInterval(() => {
      lastRect.current = "";
      report();
    }, 2000);
    window.addEventListener("resize", report);
    document.addEventListener("scroll", report, true);
    return () => {
      observer?.disconnect();
      window.clearInterval(timer);
      window.removeEventListener("resize", report);
      document.removeEventListener("scroll", report, true);
    };
  }, [visible, report]);

  // Some da tela (esconder, reconectar, desmontar): esconde a view nativa.
  useEffect(() => {
    if (visible) return;
    lastRect.current = "";
    void localCamera?.hidePreview?.().catch(() => {});
  }, [visible, localCamera]);
  useEffect(
    () => () => {
      // Também no remonte do StrictMode: zera o último retângulo para reenviar.
      lastRect.current = "";
      void localCamera?.hidePreview?.().catch(() => {});
    },
    [localCamera],
  );

  useEffect(() => {
    void localCamera?.setPreviewMirrored?.({ mirrored: mirror }).catch(() => {});
  }, [localCamera, mirror]);

  useEffect(() => {
    void localCamera?.setPreviewRotation?.({ degrees: rotation }).catch(() => {});
  }, [localCamera, rotation]);

  useEffect(() => {
    if (!localCamera) return;
    let disposed = false;
    let remove: (() => Promise<void>) | null = null;
    localCamera
      .addListener("previewAvailability", (e) => setUnavailable(!e.available))
      .then((h) => {
        if (disposed) void h.remove();
        else remove = () => h.remove();
      })
      .catch(() => {});
    return () => {
      disposed = true;
      void remove?.();
    };
  }, [localCamera]);

  const toggle = () => {
    const next = !hidden;
    writeHidden(next);
    setHidden(next);
  };

  return (
    <section aria-label={t("mobile.stream.previewLabel")} className="flex min-h-40 flex-1 flex-col gap-2">
      <div className="flex items-center justify-between gap-2">
        <span className="text-sm text-text-muted">{t("mobile.stream.previewLabel")}</span>
        <Button variant="ghost" size="sm" aria-pressed={hidden} onClick={toggle}>
          {hidden ? <Eye aria-hidden="true" /> : <EyeOff aria-hidden="true" />}
          <span>{t(hidden ? "mobile.stream.previewShow" : "mobile.stream.previewHide")}</span>
        </Button>
      </div>
      <div
        ref={markerRef}
        data-testid="preview-marker"
        className="flex min-h-0 flex-1 items-center justify-center rounded-lg bg-bg-raised px-4 text-center text-sm text-text-muted"
      >
        {unavailable && !hidden ? t("mobile.stream.previewUnavailable") : null}
      </div>
    </section>
  );
}
