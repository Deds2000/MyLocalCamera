// F10-T09 — Controles de câmera na tela Transmitindo (ui/mobile.md §3.8).
//
// Zoom compacto com marcas das lentes logo abaixo da prévia; painel recolhido (padrão) com
// exposição, trava de exposição e foco. O valor exibido vem sempre do `STATE.controls`
// (só o arraste do slider guarda valor local); cada mudança vira `setControl`, que passa pelo
// mesmo reducer do SET do PC. Sem `caps.controls` (celular antigo) nada é renderizado.

import { useEffect, useState } from "react";
import { useTranslation } from "react-i18next";
import { Aperture, ChevronDown, Lock, ScanEye, SlidersHorizontal } from "lucide-react";
import { Button } from "@/components/ui/button";
import { useApp } from "@/state/AppProvider";
import { activeControlsCaps, focusSupport, formatNumber, isLensKind, zoomMarks } from "@/state/controls";
import { cn } from "@/lib/utils";

type ControlValue = number | boolean | string;

const FOCUS_MODES = ["auto", "tap", "locked"] as const;

export function CameraControls() {
  const { t, i18n } = useTranslation();
  const { state, localCamera } = useApp();
  const [open, setOpen] = useState(false);
  const [dragZoom, setDragZoom] = useState<number | null>(null);
  const [dragEv, setDragEv] = useState<number | null>(null);

  const caps = activeControlsCaps(state.stream);
  const controls = state.stream.controls;
  const focus = caps ? focusSupport(caps, controls) : null;
  const tapEnabled = focus?.tap ?? false;

  // O toque na prévia nativa só vale com foco disponível (o anel de foco é nativo).
  useEffect(() => {
    void localCamera?.setPreviewTapEnabled?.({ enabled: tapEnabled }).catch(() => {});
  }, [localCamera, tapEnabled]);

  if (!caps || !focus) return null;

  const send = (key: string, value: ControlValue): void => {
    void localCamera?.setControl?.({ key, value }).catch(() => {});
  };
  const lang = i18n.language;
  const zoom = caps.zoom;
  const ev = caps.ev;
  const zoomValue = dragZoom ?? controls?.zoom ?? zoom?.min ?? 1;
  const evValue = dragEv ?? controls?.ev ?? 0;
  const lens = controls?.lens ?? "";
  const mode = FOCUS_MODES.find((m) => m === controls?.focus.mode) ?? "auto";
  const marks = zoom ? zoomMarks(caps) : [];
  const span = zoom ? zoom.max - zoom.min : 0;
  const hasPanel = !!ev || caps.aeLock || !!caps.focus;

  return (
    <section aria-label={t("mobile.controls.title")} className="flex flex-col gap-1">
      {zoom && span > 0 && (
        <div className="flex items-center gap-2">
          <span
            data-testid="zoom-readout"
            className="w-24 shrink-0 text-xs tabular-nums text-text-muted"
          >
            {formatNumber(zoomValue, lang, 1)}×
            {isLensKind(lens) && ` · ${t(`mobile.controls.lens.${lens}`)}`}
          </span>
          <div className="relative flex-1 pb-5">
            <input
              type="range"
              aria-label={t("mobile.controls.zoom")}
              className="h-6 w-full accent-primary"
              min={zoom.min}
              max={zoom.max}
              step={zoom.step}
              value={zoomValue}
              onChange={(e) => {
                const v = Number(e.target.value);
                setDragZoom(v);
                send("controls.zoom", v);
              }}
              onPointerUp={() => setDragZoom(null)}
              onKeyUp={() => setDragZoom(null)}
              onBlur={() => setDragZoom(null)}
            />
            {marks.map((m) => (
              <button
                key={m.value}
                type="button"
                data-testid="zoom-mark"
                className="absolute bottom-0 -translate-x-1/2 px-1 text-xs tabular-nums text-text-muted hover:text-text"
                style={{ left: `${((m.value - zoom.min) / span) * 100}%` }}
                onClick={() => {
                  setDragZoom(null);
                  send("controls.zoom", m.value);
                }}
              >
                {formatNumber(m.value, lang, m.value % 1 === 0 ? 0 : 1)}×
              </button>
            ))}
          </div>
          {hasPanel && (
            <Button
              variant="secondary"
              size="icon"
              className="shrink-0"
              aria-expanded={open}
              aria-label={t("mobile.controls.panel")}
              onClick={() => setOpen(!open)}
            >
              {open ? <ChevronDown aria-hidden="true" /> : <SlidersHorizontal aria-hidden="true" />}
            </Button>
          )}
        </div>
      )}

      {open && hasPanel && (
        <div className="flex flex-col gap-2 rounded-lg bg-bg-raised p-3">
          {ev && (
            <label className="flex items-center gap-2 text-xs text-text-muted">
              <span className="w-24 shrink-0">
                {t("mobile.controls.exposure")} {evValue > 0 ? "+" : ""}
                {formatNumber(evValue, lang, 1)}
              </span>
              <input
                type="range"
                aria-label={t("mobile.controls.exposure")}
                className="h-6 flex-1 accent-primary"
                min={ev.min}
                max={ev.max}
                step={ev.step}
                value={evValue}
                onChange={(e) => {
                  const v = Number(e.target.value);
                  setDragEv(v);
                  send("controls.ev", v);
                }}
                onPointerUp={() => setDragEv(null)}
                onKeyUp={() => setDragEv(null)}
                onBlur={() => setDragEv(null)}
              />
            </label>
          )}
          <div className="grid grid-cols-3 gap-2">
            {caps.aeLock && (
              <Button
                variant={controls?.aeLock ? "default" : "secondary"}
                size="sm"
                aria-pressed={!!controls?.aeLock}
                onClick={() => send("controls.aeLock", !controls?.aeLock)}
              >
                <Lock aria-hidden="true" />
                <span className="truncate">{t("mobile.controls.exposureLock")}</span>
              </Button>
            )}
            <Button
              variant={mode === "locked" ? "default" : "secondary"}
              size="sm"
              aria-pressed={mode === "locked"}
              disabled={!focus.lock}
              title={!focus.lock && focus.reasonKey ? t(focus.reasonKey) : undefined}
              onClick={() => send("controls.focus.mode", "locked")}
            >
              <ScanEye aria-hidden="true" />
              <span className="truncate">{t("mobile.controls.focusLock")}</span>
            </Button>
            <Button
              variant={mode === "auto" ? "default" : "secondary"}
              size="sm"
              aria-pressed={mode === "auto"}
              disabled={!focus.lock && !focus.tap}
              title={!focus.lock && !focus.tap && focus.reasonKey ? t(focus.reasonKey) : undefined}
              onClick={() => send("controls.focus.mode", "auto")}
            >
              <Aperture aria-hidden="true" />
              <span className="truncate">{t("mobile.controls.focusAuto")}</span>
            </Button>
          </div>
          <p
            role="status"
            className={cn("flex items-center gap-1 text-xs", focus.reasonKey ? "text-warn" : "text-text-muted")}
          >
            {focus.reasonKey ? t(focus.reasonKey) : t(`mobile.controls.focus.${mode}`)}
          </p>
        </div>
      )}
    </section>
  );
}
