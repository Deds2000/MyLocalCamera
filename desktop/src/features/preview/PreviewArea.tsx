import { useCallback, useEffect, useRef, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { getCurrentWindow } from "@tauri-apps/api/window";
import { useTranslation } from "react-i18next";
import { toast } from "sonner";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { LoaderCircle, Shield, TriangleAlert } from "lucide-react";
import { Button } from "@/components/ui/button";
import { PreviewFrame } from "@/components/PreviewFrame";
import { appStore, type AppStore } from "@/store";
import { selectMirror, selectPresentationPending, selectRotation } from "@/features/camera/presentation";
import { EmptyState } from "./EmptyState";
import { UsbDeviceList } from "@/features/connection/usb/UsbDeviceList";
import { PreviewCanvas } from "./PreviewCanvas";
import { PreviewOverlays } from "./PreviewOverlays";
import { useTapFocus } from "./useTapFocus";
import { Toolbar } from "./Toolbar";
import { useShortcuts } from "@/hooks/useShortcuts";
import { DECODE_RECOVERED_EVENT, tauri, type TauriClient } from "@/lib/tauri";
import { previewPadding } from "@/app/layout";

interface PreviewAreaProps {
  width: number;
  store?: StoreApi<AppStore>;
  client?: TauriClient;
}

const errorTranslation: Record<string, string> = {
  bad_token: "common.errors.bad_token",
  not_approved: "common.errors.not_approved",
  revoked: "common.errors.revoked",
  busy: "common.errors.busy",
  connection_lost: "common.errors.connection_lost",
  PREVIEW_UNAVAILABLE: "desktop.preview.unavailable",
  SERVER_RESTART_FAILED: "desktop.health.retryFailed",
};

// UI wait for the phone's retries; does not stop the phone or change protocol backoff.
const reconnectWaitMs = 30_000;

function isDimension(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && value > 0;
}

export function PreviewArea({ width, store = appStore, client = tauri }: PreviewAreaProps) {
  const { t } = useTranslation();
  const connection = useStore(store, (state) => state.connection);
  const fullscreen = useStore(store, (state) => state.ui.fullscreen);
  const presentationPending = useStore(store, selectPresentationPending);
  const mirror = useStore(store, selectMirror);
  const rotation = useStore(store, selectRotation);
  const cameraVideo = useStore(store, (state) => state.cameraState?.video);
  const pending = useStore(store, (state) => state.trust.pending);
  const [actionFailed, setActionFailed] = useState(false);
  const [retrying, setRetrying] = useState(false);
  const lastRecoveryToast = useRef(-Infinity);

  useShortcuts(store);
  const tap = useTapFocus(store, client);

  const stopWaiting = useCallback(() => {
    const state = store.getState();
    if (state.connection.state === "reconnecting") state.setConnectionError("connection_lost");
  }, [store]);

  useEffect(() => {
    if (connection.state !== "reconnecting") return;
    const timer = window.setTimeout(stopWaiting, reconnectWaitMs);
    return () => window.clearTimeout(timer);
  }, [connection.state, stopWaiting]);

  useEffect(() => {
    let cancelled = false;
    // Override só enquanto a mudança local espera o STATE (atualização
    // otimista); confirmada, rejeitada ou expirada, valem os valores do quadro.
    const call = presentationPending
      ? invoke<void>("set_preview_presentation", { mirror, rotation })
      : invoke<void>("clear_preview_presentation");
    void call.catch(() => {
      const state = store.getState();
      if (!cancelled && state.connection.state === "connected") {
        state.setConnectionError("PREVIEW_UNAVAILABLE");
      }
    });
    return () => { cancelled = true; };
  }, [presentationPending, mirror, rotation, store]);

  useEffect(() => {
    let disposed = false;
    let unlisten: (() => void) | undefined;
    void client.listen(DECODE_RECOVERED_EVENT, () => {
      const now = performance.now();
      const inBurst = now - lastRecoveryToast.current < 2_000;
      lastRecoveryToast.current = now;
      if (disposed || inBurst) return;
      toast.success(t("desktop.errors.decode"), { id: "preview-decode-recovered" });
    }).then((stop) => {
      if (disposed) stop();
      else unlisten = stop;
    }).catch(() => undefined);
    return () => {
      disposed = true;
      unlisten?.();
    };
  }, [client, t]);

  const handleCanvasError = useCallback(() => {
    store.getState().setConnectionError("PREVIEW_UNAVAILABLE");
  }, [store]);

  const retry = async () => {
    if (retrying) return;
    setRetrying(true);
    try {
      await client.restartServer();
      store.getState().setFullscreen(false);
    } catch {
      store.getState().setConnectionError("SERVER_RESTART_FAILED");
    } finally {
      setRetrying(false);
    }
  };

  const showApproval = async () => {
    setActionFailed(false);
    try {
      const window = getCurrentWindow();
      await window.show();
      await window.setFocus();
    } catch {
      setActionFailed(true);
    }
  };

  const videoHeight = cameraVideo && isDimension(cameraVideo.height) ? cameraVideo.height : null;
  const errorKey = errorTranslation[connection.errorCode ?? ""] ?? "common.errors.generic";
  const content = connection.state === "error" ? (
    <div
      data-testid="preview-error"
      role="alert"
      className="m-auto flex w-full max-w-md flex-col items-center justify-center gap-3 p-4 text-center"
    >
      <TriangleAlert className="size-8 text-danger" aria-hidden="true" />
      <h2 className="text-base font-semibold">{t("common.state.error")}</h2>
      <p className="max-w-md text-sm text-text-muted">{t(errorKey)}</p>
      <div className="flex flex-wrap justify-center gap-2">
        <Button type="button" variant="outline" disabled={retrying} onClick={() => void retry()}>
          {retrying ? t("desktop.health.retrying") : t("common.actions.retry")}
        </Button>
        <Button
          type="button"
          variant="ghost"
          onClick={() => {
            store.getState().setFullscreen(false);
            store.getState().setActiveTab("connection");
          }}
        >
          {t("desktop.preview.pairAgain")}
        </Button>
      </div>
      {/* Cabo USB recolocado: o Conectar fica aqui mesmo, sem ir ao painel. */}
      <div className="mt-2 w-full text-left">
        <UsbDeviceList store={store} />
      </div>
    </div>
  ) : connection.state === "waiting" ? (
    <EmptyState />
  ) : connection.state === "connecting" ? (
    <div
      data-testid="preview-connecting"
      role="status"
      aria-live="polite"
      className="flex h-full w-full items-center justify-center gap-3 bg-raised text-sm"
    >
      <LoaderCircle className="size-5 motion-safe:animate-spin" aria-hidden="true" />
      {t("desktop.preview.connecting")}
    </div>
  ) : connection.state === "pending" ? (
    <div
      data-testid="preview-pending"
      className="flex h-full w-full flex-col items-center justify-center gap-3 bg-raised p-4 text-center"
    >
      <Shield className="size-8 text-brand" aria-hidden="true" />
      <h2 className="text-base font-semibold">{t("desktop.preview.pendingTitle")}</h2>
      {pending ? <p className="text-sm text-text-muted">{pending.name}</p> : null}
      <Button type="button" variant="outline" onClick={() => void showApproval()}>
        {t("desktop.preview.pendingAction")}
      </Button>
      {actionFailed ? <p role="status" className="text-sm text-danger">{t("common.errors.generic")}</p> : null}
    </div>
  ) : connection.state === "connected" || connection.state === "reconnecting" ? (
    <div className="absolute inset-0 bg-black">
      <PreviewCanvas
        fullscreen={fullscreen}
        reconnecting={connection.state === "reconnecting"}
        onError={handleCanvasError}
        onTap={(event) => void tap.onTap(event)}
        tapEnabled={tap.enabled}
      >
        {tap.ring ? (
          <span
            key={tap.ring.id}
            data-testid="focus-ring"
            aria-hidden="true"
            style={{ left: tap.ring.x, top: tap.ring.y }}
            className="pointer-events-none absolute size-14 -translate-x-1/2 -translate-y-1/2 rounded-full border-2 border-white shadow-[0_0_0_1px_rgba(0,0,0,0.5)] motion-safe:animate-ping"
          />
        ) : null}
      </PreviewCanvas>
      <PreviewOverlays
        store={store}
        height={videoHeight}
        reconnecting={connection.state === "reconnecting"}
      />
      {connection.state === "reconnecting" ? (
        <div
          data-testid="preview-reconnecting"
          role="status"
          aria-live="polite"
          className="absolute inset-0 flex flex-col items-center justify-center gap-3 bg-black/50 text-sm text-white"
        >
          <LoaderCircle className="size-6 motion-safe:animate-spin" aria-hidden="true" />
          {t("desktop.preview.reconnecting", {
            stage: t(connection.reconnectStage === 2 ? "desktop.preview.reconnectHandshake" : "desktop.preview.reconnectWaiting"),
          })}
          <Button type="button" variant="secondary" onClick={stopWaiting}>
            {t("desktop.preview.stopWaiting")}
          </Button>
        </div>
      ) : <Toolbar store={store} />}
    </div>
  ) : (
    <div data-testid="preview-placeholder" className="h-full w-full bg-raised" />
  );

  if ((connection.state === "waiting" || connection.state === "error") && !fullscreen) {
    // Estado vazio e erro: conteúdo de altura variável (QR/USB) fora da moldura
    // 16:9; rolagem só no nível da página quando a janela for baixa demais.
    return (
      <section
        data-testid="preview"
        className="relative flex min-h-0 min-w-0 flex-1 flex-col overflow-y-auto bg-raised"
        style={{ padding: previewPadding(width) }}
      >
        {connection.state === "waiting" ? <EmptyState /> : content}
      </section>
    );
  }

  return (
    <section
      data-testid="preview"
      className={`relative flex min-h-0 min-w-0 flex-1 items-center justify-center ${
        fullscreen ? "bg-black" : "bg-raised"
      }`}
      style={{ padding: fullscreen ? 0 : previewPadding(width) }}
    >
      <PreviewFrame
        className={fullscreen
          ? "h-full w-full !aspect-auto !rounded-none !border-0 !shadow-none"
          : "max-h-full max-w-full"}
      >
        {content}
      </PreviewFrame>
    </section>
  );
}
