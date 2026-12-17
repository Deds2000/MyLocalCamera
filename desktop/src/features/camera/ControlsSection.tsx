// F10-T11: seção "Controles da câmera" (zoom, exposição, foco). Tudo espelha o
// STATE do celular; o valor otimista (pending) vale até o STATE confirmar.
import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { SettingRow } from "@/components/SettingRow";
import { Slider } from "@/components/ui/slider";
import { Switch } from "@/components/ui/switch";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { appStore, type AppStore } from "@/store";
import { getPath } from "@/store/camera-reconcile";
import { useControlsView } from "./controls-view";
import { CONTROLS_DEBOUNCE_MS, setAeLock, setEv, setFocusMode, setZoom } from "./controls-api";

/** Valor do slider enquanto arrasta; depois de soltar, cede ao valor do STATE/pending. */
function useDragValue(external: number, send: (value: number) => void) {
  const [draft, setDraft] = useState<number | null>(null);
  const timer = useRef<number | undefined>(undefined);
  useEffect(() => () => window.clearTimeout(timer.current), []);
  return {
    value: draft ?? external,
    change: (value: number) => {
      window.clearTimeout(timer.current);
      setDraft(value);
      send(value);
    },
    release: () => {
      window.clearTimeout(timer.current);
      timer.current = window.setTimeout(() => setDraft(null), CONTROLS_DEBOUNCE_MS + 400);
    },
  };
}

export function ControlsSection({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t, i18n } = useTranslation();
  const view = useControlsView(store);
  const connected = useStore(store, (s) => s.connection.state === "connected");
  const pending = useStore(store, (s) => s.cameraPending);
  const state = useStore(store, (s) => s.cameraState);
  const caps = view.caps;
  const live = view.state;

  const num = (n: number) => n.toLocaleString(i18n.language, { maximumFractionDigits: 2 });
  const read = (key: string, fallback: unknown) => (pending[key] ? pending[key].value : getPath(state, key) ?? fallback);

  const zoom = useDragValue(Number(read("controls.zoom", live?.zoom ?? 1)), (v) => setZoom(v, store));
  const ev = useDragValue(Number(read("controls.ev", live?.ev ?? 0)), (v) => setEv(v, store));
  if (!caps) return null; // celular antigo (sem 1.2): sem seção.

  const ready = connected && live !== undefined;
  const reason = connected ? undefined : t("desktop.camera.controls.noSession");
  const applies = (...keys: string[]) =>
    t(keys.some((k) => pending[k]) ? "desktop.toolbar.applying" : "desktop.camera.appliedOnPhone");
  const noFocusLens = view.noFocusLens;
  const focusReason = reason ?? (noFocusLens ? t("desktop.camera.controls.noFocusLens") : undefined);
  const focusOff = !ready || noFocusLens;
  const aeLock = read("controls.aeLock", false) === true;
  const focusMode = String(read("controls.focus.mode", "auto"));
  const lensKind = live?.lens ?? "main";
  const lensKnown = lensKind === "ultrawide" || lensKind === "main" || lensKind === "tele";

  return (
    <section aria-labelledby="camera-controls-heading" data-testid="camera-controls" className="space-y-3">
      <h3 id="camera-controls-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
        {t("desktop.camera.controls.title")}
      </h3>

      {caps.zoom ? (
        <SettingRow
          label={t("desktop.camera.controls.zoom")}
          description={lensKnown ? t(`desktop.camera.controls.lens.${lensKind}`) : applies("controls.zoom")}
          disabledReason={reason}
        >
          <div className="w-44 space-y-1">
            <div className="flex items-center gap-2">
              <Slider
                aria-label={t("desktop.camera.controls.zoom")}
                value={[zoom.value]}
                min={caps.zoom.min}
                max={caps.zoom.max}
                step={caps.zoom.step}
                disabled={!ready}
                onValueChange={([v]) => zoom.change(v ?? caps.zoom!.min)}
                onValueCommit={zoom.release}
              />
              <span data-testid="zoom-value" className="w-12 shrink-0 text-right text-xs text-text-muted">
                {t("desktop.camera.controls.zoomValue", { value: num(zoom.value) })}
              </span>
            </div>
            <div className="relative h-4" aria-hidden={false}>
              {caps.zoom.lenses.map((lens) => {
                const span = caps.zoom!.max - caps.zoom!.min;
                const left = span > 0 ? ((lens.from - caps.zoom!.min) / span) * 100 : 0;
                return (
                  <button
                    key={lens.kind}
                    type="button"
                    data-testid="zoom-tick"
                    disabled={!ready}
                    style={{ left: `${left}%` }}
                    className="absolute -translate-x-1/2 text-[10px] text-text-muted hover:text-foreground disabled:pointer-events-none"
                    onClick={() => { zoom.change(lens.from); zoom.release(); }}
                  >
                    {t("desktop.camera.controls.zoomValue", { value: num(lens.from) })}
                  </button>
                );
              })}
            </div>
          </div>
        </SettingRow>
      ) : null}

      {caps.ev ? (
        <SettingRow label={t("desktop.camera.controls.ev")} description={applies("controls.ev")} disabledReason={reason}>
          <div className="flex w-44 items-center gap-2">
            <Slider
              aria-label={t("desktop.camera.controls.ev")}
              value={[ev.value]}
              min={caps.ev.min}
              max={caps.ev.max}
              step={caps.ev.step}
              disabled={!ready}
              onValueChange={([v]) => ev.change(v ?? 0)}
              onValueCommit={ev.release}
            />
            <span data-testid="ev-value" className="w-16 shrink-0 text-right text-xs text-text-muted">
              {t("desktop.camera.controls.evValue", { value: `${ev.value > 0 ? "+" : ""}${num(ev.value)}` })}
            </span>
          </div>
        </SettingRow>
      ) : null}

      {caps.aeLock ? (
        <SettingRow label={t("desktop.camera.controls.aeLock")} description={applies("controls.aeLock")} disabledReason={reason}>
          <Switch
            aria-label={t("desktop.camera.controls.aeLock")}
            checked={aeLock}
            disabled={!ready}
            onCheckedChange={(checked) => void setAeLock(checked, store)}
          />
        </SettingRow>
      ) : null}

      {caps.focus ? (
        <SettingRow
          label={t("desktop.camera.controls.focus")}
          description={t(`desktop.camera.controls.focusState.${focusMode === "tap" || focusMode === "locked" ? focusMode : "auto"}`)}
          disabledReason={focusReason}
        >
          <ToggleGroup
            type="single"
            value={focusMode === "locked" ? "locked" : focusMode === "auto" ? "auto" : ""}
            disabled={focusOff}
            aria-label={t("desktop.camera.controls.focus")}
            onValueChange={(value) => {
              if (value === "auto" || value === "locked") void setFocusMode(value, store);
            }}
            className="gap-0 rounded-md border border-input"
          >
            <ToggleGroupItem value="auto" className="h-8 rounded-none px-2 text-xs first:rounded-l-md last:rounded-r-md">
              {t("desktop.camera.controls.focusAuto")}
            </ToggleGroupItem>
            {caps.focus.lock ? (
              <ToggleGroupItem value="locked" className="h-8 rounded-none px-2 text-xs first:rounded-l-md last:rounded-r-md">
                {t("desktop.camera.controls.focusLock")}
              </ToggleGroupItem>
            ) : null}
          </ToggleGroup>
        </SettingRow>
      ) : null}
      {caps.focus?.tap ? (
        <p data-testid="tap-hint" className="text-xs text-text-muted">{t("desktop.camera.controls.tapHint")}</p>
      ) : null}
    </section>
  );
}
