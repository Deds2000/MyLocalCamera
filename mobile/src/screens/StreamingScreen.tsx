// F2-T03 — Tela: Transmitindo (a principal) — ui/mobile.md §3.8.
//
// Prévia nativa da câmera (F7-T03, `CameraPreview`). Stats/avisos chegam pelo provider
// (ação `STATS`, ≤ 2 Hz). `reduce-glass` ligado nesta tela (§3.2). A
// sobreposição de reconexão (F5-T09) acompanha a etapa da cadeia
// (mDNS → últimos hosts → falhou) vinda do evento nativo `reconnectStage`;
// em "falhou" oferece Escanear QR / Manual (cartão F5-T09, passo 3).

import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import {
  Check,
  Circle,
  FlipHorizontal2,
  Loader2,
  Mic,
  RotateCw,
  Square,
  TriangleAlert,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { CameraPreview } from "@/components/CameraPreview";
import { LiveRing } from "@/components/LiveRing";
import { SegmentedControl } from "@/components/SegmentedControl";
import { StatTile } from "@/components/StatTile";
import { StatusChip } from "@/components/StatusChip";
import { useApp } from "@/state/AppProvider";
import type { CameraMode } from "@/state/connection";
import { cn } from "@/lib/utils";

function ReconnectingOverlay() {
  const { t } = useTranslation();
  const { state, dispatch } = useApp();
  const conn = state.connection;
  if (conn.kind !== "reconnecting") return null;
  // Etapa da cadeia (F5-T09): sem evento ainda, a cadeia começa pelo
  // mDNS — "Procurando o PC na rede." em andamento (§3.8).
  const stage = conn.stage ?? "discovery";
  const failed = stage === "failed";
  const go = (route: "scan" | "manual") => {
    dispatch({ type: "GO_HOME" });
    dispatch({ type: "ROUTE", route });
  };
  // §3.8: 3 etapas — concluído (✓) / em andamento (spinner) / pendente.
  // Em "falhou", a 3ª etapa fica destacada e as ações viram Escanear/Manual.
  const steps = [
    { key: "mobile.reconnect.discovery", done: stage !== "discovery", active: stage === "discovery" },
    { key: "mobile.reconnect.lastAddresses", done: failed, active: stage === "lastAddresses" },
    { key: "mobile.reconnect.failed", done: false, active: failed },
  ];
  // A etapa ativa sempre existe (stage ∈ {discovery, lastAddresses,
  // failed}); o fallback só satisfaz o `noUncheckedIndexedAccess`.
  const activeKey = steps.find((s) => s.active)?.key ?? "mobile.reconnect.discovery";
  return (
    <div className="absolute inset-0 z-10 flex items-center justify-center bg-bg/85 p-5">
      <div
        role="dialog"
        aria-label={t("mobile.reconnect.title")}
        className="w-full max-w-sm rounded-lg border border-glass-border bg-bg-raised p-5 shadow-overlay"
      >
        <h2 className="text-lg font-semibold">{t("mobile.reconnect.title")}</h2>
        <ul className="mt-4 flex flex-col gap-3 text-sm">
          {steps.map((step) => (
            <li
              key={step.key}
              className={cn("flex items-center gap-2", !step.done && !step.active && "text-text-muted")}
            >
              {step.done ? (
                <Check className="h-4 w-4 text-ok" aria-hidden="true" />
              ) : step.active ? (
                failed ? (
                  <TriangleAlert className="h-4 w-4 text-warn" aria-hidden="true" />
                ) : (
                  <Loader2
                    className="h-4 w-4 animate-spin text-warn motion-reduce:animate-none"
                    aria-hidden="true"
                  />
                )
              ) : (
                <Circle className="h-4 w-4" aria-hidden="true" />
              )}
              <span>{t(step.key)}</span>
            </li>
          ))}
        </ul>
        {/* A etapa atual é anunciada a leitores de tela (só texto; os
            ícones são decorativos — `aria-hidden`). */}
        <p role="status" className="sr-only">
          {t(activeKey)}
        </p>
        <div className="mt-5 flex flex-col gap-2">
          <Button className="h-12 w-full" onClick={() => go("scan")}>
            {t("mobile.scan.title")}
          </Button>
          {failed ? (
            <Button variant="outline" className="h-12 w-full" onClick={() => go("manual")}>
              {t("mobile.manual.title")}
            </Button>
          ) : (
            <Button
              variant="outline"
              className="h-12 w-full"
              onClick={() => dispatch({ type: "GO_HOME" })}
            >
              {t("common.actions.cancel")}
            </Button>
          )}
        </div>
      </div>
    </div>
  );
}

/** Código nativo → chave i18n; código desconhecido cai no erro genérico de captura. */
function audioErrorKey(code: string): string {
  return code === "mic_denied" ? "mobile.stream.audioError.mic_denied" : "mobile.stream.audioError.capture_failed";
}

function WarnBanner({ children }: { children: string }) {
  return (
    <div className="flex items-center gap-2 rounded-md border border-warn/40 bg-warn/10 px-3 py-2 text-sm text-warn">
      <TriangleAlert className="h-4 w-4 shrink-0" aria-hidden="true" />
      <span>{children}</span>
    </div>
  );
}

export function StreamingScreen() {
  const { t } = useTranslation();
  const { state, dispatch, openPermissionSettings } = useApp();

  const rejectedAt = state.stream.rejectedAt;
  useEffect(() => {
    if (rejectedAt === null) return;
    const timer = window.setTimeout(() => dispatch({ type: "SETTING_REJECTED", at: null }), 4000);
    return () => window.clearTimeout(timer);
  }, [rejectedAt, dispatch]);

  const conn = state.connection;
  if (conn.kind !== "streaming" && conn.kind !== "reconnecting") return null;

  const reconnecting = conn.kind === "reconnecting";
  const { stats, warnings, camera, mic, mirror, rotation, reconfiguring, audioError } = state.stream;
  const micDenied = state.permissions.mic === "denied";

  const cameraLabel = t(camera === "back" ? "common.camera.back" : "common.camera.front");
  const bitrate = stats.bitrateKbps !== null ? (stats.bitrateKbps / 1000).toFixed(1) : "";

  const cameraOptions = [
    { value: "back", label: t("common.camera.back") },
    { value: "front", label: t("common.camera.front") },
  ];

  return (
    <main className="relative flex h-full flex-col gap-4 overflow-y-auto px-5 pb-6 pt-8 reduce-glass">
      <header className="flex items-center justify-between gap-3">
        <StatusChip
          state={reconnecting ? "reconnecting" : "streaming"}
          label={t(reconnecting ? "common.state.reconnecting" : "common.state.streaming")}
        />
        <span className="min-w-0 truncate text-sm font-medium">{conn.target.name}</span>
      </header>

      <div className="flex flex-col items-center gap-2 py-4">
        <div className="flex items-center gap-3">
          <LiveRing active={!reconnecting} size={18} label={t("common.state.live")} />
          <span className="text-sm font-semibold tracking-wide">{t("common.state.live")}</span>
        </div>
        <p className="text-sm text-text-muted">
          {t("mobile.stream.status", { name: conn.target.name })}
        </p>
      </div>

      {rejectedAt !== null && <WarnBanner>{t("mobile.stream.settingRejected")}</WarnBanner>}

      {micDenied ? (
        <div className="flex items-center justify-between gap-2">
          <WarnBanner>{t("mobile.stream.micDenied")}</WarnBanner>
          <Button size="sm" variant="outline" onClick={() => void openPermissionSettings()}>
            {t("common.actions.openSettings")}
          </Button>
        </div>
      ) : (
        audioError !== null && <WarnBanner>{t(audioErrorKey(audioError))}</WarnBanner>
      )}

      {(warnings.slow || warnings.hot || warnings.battery) && (
        <div className="flex flex-col gap-2">
          {warnings.slow && <WarnBanner>{t("mobile.stream.warnSlow")}</WarnBanner>}
          {warnings.hot && <WarnBanner>{t("mobile.stream.warnHot")}</WarnBanner>}
          {warnings.battery && <WarnBanner>{t("mobile.stream.warnBattery")}</WarnBanner>}
        </div>
      )}

      <div className="grid grid-cols-2 gap-2">
        <StatTile label={t("mobile.stream.bitrate")} value={bitrate} unit="Mbps" />
        <StatTile label={t("mobile.stream.latency")} value={stats.rttMs ?? ""} unit="ms" />
        <StatTile label={t("mobile.stream.dropped")} value={stats.dropped} />
        <StatTile label={t("mobile.stream.camera")} value={cameraLabel} />
      </div>

      <SegmentedControl
        options={cameraOptions}
        value={camera}
        onChange={(value) => dispatch({ type: "CAMERA", camera: value as CameraMode })}
        ariaLabel={t("mobile.stream.camera")}
        className="w-full"
      />
      {reconfiguring && (
        <div role="status" className="flex items-center justify-center gap-2 text-sm text-text-muted">
          <Loader2 className="h-4 w-4 animate-spin motion-reduce:animate-none" aria-hidden="true" />
          <span>{t("mobile.stream.applying")}</span>
        </div>
      )}

      <div className="grid grid-cols-3 gap-2">
        <Button
          variant={mic && !micDenied ? "default" : "secondary"}
          className="h-14 w-full"
          aria-pressed={mic && !micDenied}
          disabled={micDenied}
          title={micDenied ? t("mobile.stream.micDenied") : undefined}
          onClick={() => dispatch({ type: "MIC_REQUEST", enabled: !mic })}
        >
          <Mic aria-hidden="true" />
          <span className="truncate">{t("mobile.stream.mic")}</span>
        </Button>
        <Button
          variant={mirror ? "default" : "secondary"}
          className="h-14 w-full"
          aria-pressed={mirror}
          onClick={() => dispatch({ type: "MIRROR" })}
        >
          <FlipHorizontal2 aria-hidden="true" />
          <span className="truncate">{t("mobile.stream.mirror")}</span>
        </Button>
        <Button
          variant="secondary"
          className="h-14 w-full"
          onClick={() => dispatch({ type: "ROTATE" })}
        >
          <RotateCw aria-hidden="true" style={{ transform: `rotate(${rotation}deg)` }} />
          <span className="truncate">{t("mobile.stream.rotate")}</span>
        </Button>
      </div>

      <CameraPreview mirror={mirror} rotation={rotation} active={!reconnecting} />

      <div className={cn("pt-2")}>
        <Button
          variant="destructive"
          className="h-14 w-full"
          onClick={() => dispatch({ type: "GO_HOME" })}
        >
          <Square aria-hidden="true" />
          {t("mobile.stream.stop")}
        </Button>
      </div>

      {reconnecting && <ReconnectingOverlay />}
    </main>
  );
}
