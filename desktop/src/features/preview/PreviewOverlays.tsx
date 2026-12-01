import { useEffect, useMemo } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { appStore, selectStats, type AppStore } from "@/store";

interface PreviewOverlaysProps {
  store?: StoreApi<AppStore>;
  height: number | null;
  reconnecting?: boolean;
}

export function PreviewOverlays({
  store = appStore,
  height,
  reconnecting = false,
}: PreviewOverlaysProps) {
  const { t, i18n } = useTranslation();
  const stats = useStore(store, selectStats);
  const dropped = useStore(store, (state) => state.recentLostFrames);
  const expireWhileReconnecting = reconnecting && dropped > 0;

  useEffect(() => {
    // Live stats expire their own samples; while disconnected they stop arriving.
    if (!expireWhileReconnecting) return;
    const timer = window.setInterval(() => store.getState().expireLostFrames(), 500);
    return () => window.clearInterval(timer);
  }, [expireWhileReconnecting, store]);

  const locale = i18n.resolvedLanguage ?? i18n.language;
  const mbps = useMemo(() => new Intl.NumberFormat(locale, {
    minimumFractionDigits: 1,
    maximumFractionDigits: 1,
  }), [locale]);
  const resolution = height && height > 0 ? `${height}p` : "—";
  const rtt = stats?.rttMs;
  const severity = rtt == null ? "normal" : rtt > 200 ? "danger" : rtt > 80 ? "warn" : "normal";

  return (
    <div
      data-testid="preview-overlays"
      className="pointer-events-none absolute left-2 top-2 z-10 flex flex-wrap items-center gap-1.5"
      aria-label={t("desktop.preview.canvasLabel")}
    >
      <span
        data-testid="preview-live-chip"
        className={`inline-flex items-center gap-1.5 rounded bg-black/75 px-2 py-1 text-xs font-semibold uppercase ${reconnecting ? "text-warn" : "text-white"}`}
      >
        <span aria-hidden="true" className={`size-1.5 rounded-full ${reconnecting ? "bg-warn" : "motion-safe:animate-pulse bg-danger"}`} />
        {reconnecting
          ? t("common.state.reconnecting")
          : t("common.state.live")}
      </span>
      <span
        data-testid="preview-resolution-chip"
        title={t("desktop.camera.resolution")}
        className="rounded bg-black/75 px-2 py-1 font-mono text-xs tabular-nums text-white"
      >
        {resolution} · {stats ? Math.round(stats.fps) : "—"}
      </span>
      <span
        data-testid="preview-bitrate-chip"
        title={t("desktop.camera.bitrate")}
        className="rounded bg-black/75 px-2 py-1 font-mono text-xs tabular-nums text-white"
      >
        {stats ? t("common.units.mbps", { value: mbps.format(stats.bitrateKbps / 1_000) }) : "—"}
      </span>
      <span
        data-testid="preview-latency-chip"
        data-severity={severity}
        className={`rounded bg-black/75 px-2 py-1 font-mono text-xs tabular-nums ${
          severity === "danger" ? "text-danger" : severity === "warn" || reconnecting ? "text-warn" : "text-white"
        }`}
      >
        {rtt == null ? "—" : t("common.units.ms", { value: Math.round(rtt) })}
      </span>
      {dropped > 0 ? (
        <span
          data-testid="preview-dropped-chip"
          className="rounded bg-black/75 px-2 py-1 font-mono text-xs tabular-nums text-white"
        >
          {t("desktop.preview.dropped", { count: dropped })}
        </span>
      ) : null}
    </div>
  );
}
