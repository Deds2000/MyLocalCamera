import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { SettingRow } from "@/components/SettingRow";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Slider } from "@/components/ui/slider";
import { Switch } from "@/components/ui/switch";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { appStore, type AppStore } from "@/store";
import { getPath, type SetItem } from "@/store/camera-reconcile";
import { fpsOptions, resolutionOptions } from "./caps-options";
import { setCameraValues } from "./camera-api";
import { activeFacing } from "./presentation";
import { useDebouncedCommit } from "./useDebouncedCommit";

/** Os cinco controles do celular (F6-T05): câmera, resolução, fps, bitrate automático e bitrate. */
export function RemoteControls({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t } = useTranslation();
  const pending = useStore(store, (s) => s.cameraPending);
  const state = useStore(store, (s) => s.cameraState);
  const caps = useStore(store, (s) => s.cameraCaps);
  const connected = useStore(store, (s) => s.connection.state === "connected");

  // Leitura sempre pendente primeiro (valor otimista), senão o espelho do STATE.
  const value = (key: string) => (pending[key] ? pending[key].value : getPath(state, key));
  const applies = (...keys: string[]) =>
    t(keys.some((key) => pending[key]) ? "desktop.toolbar.applying" : "desktop.camera.appliedOnPhone");

  const facing = activeFacing(state, pending);
  const sessionReason = connected ? undefined : t("desktop.camera.noSession");
  const width = Number(value("video.width"));
  const height = Number(value("video.height"));
  const fps = Number(value("video.fps"));
  const autoOn = value("video.bitrateAuto") === true;

  const resolutions = resolutionOptions(caps, facing);
  const fpsList = fpsOptions(caps, facing, width, height);
  const currentRes = `${width}x${height}`;

  const onFacing = (next: string) => {
    if (next === "back" || next === "front") {
      void setCameraValues([{ key: "camera.active", value: next }], store);
    }
  };
  // Resolução: SEMPRE width+height no mesmo SET; se o fps atual não existe no modo novo,
  // inclui o primeiro fps do modo no mesmo lote (a validação do celular é atômica).
  const onResolution = (id: string) => {
    const option = resolutions.find((res) => res.id === id);
    if (!option) return;
    const items: SetItem[] = [
      { key: "video.width", value: option.w },
      { key: "video.height", value: option.h },
    ];
    const fpsForMode = fpsOptions(caps, facing, option.w, option.h);
    if (fpsForMode.length > 0 && !fpsForMode.includes(fps)) items.push({ key: "video.fps", value: fpsForMode[0]! });
    void setCameraValues(items, store);
  };
  const onFps = (next: string) => void setCameraValues([{ key: "video.fps", value: Number(next) }], store);
  const onAuto = (checked: boolean) => void setCameraValues([{ key: "video.bitrateAuto", value: checked }], store);

  // Slider em Mbps na tela; o SET vai em kbps inteiro, com debounce (não envia a cada pixel).
  const slider = useDebouncedCommit(
    Number(value("video.bitrateKbps") ?? 8000) / 1000,
    (mbps) => void setCameraValues([{ key: "video.bitrateKbps", value: Math.round(mbps * 1000) }], store),
  );
  const bitrateDisabled = !connected || autoOn;
  const bitrateReason = !connected ? t("desktop.camera.noSession") : autoOn ? t("desktop.camera.bitrateAutoOn") : undefined;

  const itemClass = "h-8 rounded-none px-2 text-xs first:rounded-l-md last:rounded-r-md";

  return (
    <>
      <section aria-labelledby="camera-source-heading" className="space-y-3">
        <h3 id="camera-source-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.camera.source")}
        </h3>
        <SettingRow label={t("desktop.camera.source")} description={applies("camera.active")} disabledReason={sessionReason}>
          <ToggleGroup
            type="single"
            value={facing}
            disabled={!connected}
            aria-label={t("desktop.camera.source")}
            onValueChange={onFacing}
            className="gap-0 rounded-md border border-input"
          >
            <ToggleGroupItem value="back" aria-label={t("desktop.preview.dualBack")} className={itemClass}>
              {t("desktop.preview.dualBack")}
            </ToggleGroupItem>
            <ToggleGroupItem value="front" aria-label={t("desktop.preview.dualFront")} className={itemClass}>
              {t("desktop.preview.dualFront")}
            </ToggleGroupItem>
            <ToggleGroupItem value="dual" disabled aria-label={t("desktop.camera.sourceDual")} className={itemClass}>
              {t("desktop.camera.sourceDual")}
            </ToggleGroupItem>
          </ToggleGroup>
        </SettingRow>
      </section>

      <section aria-labelledby="camera-quality-heading" className="space-y-3">
        <h3 id="camera-quality-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.camera.quality")}
        </h3>
        <SettingRow label={t("desktop.camera.resolution")} description={applies("video.width", "video.height")} disabledReason={sessionReason}>
          <Select
            value={resolutions.some((res) => res.id === currentRes) ? currentRes : undefined}
            onValueChange={onResolution}
            disabled={!connected}
          >
            <SelectTrigger aria-label={t("desktop.camera.resolution")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
            <SelectContent>
              {resolutions.map((res) => (
                <SelectItem key={res.id} value={res.id}>{res.label}</SelectItem>
              ))}
            </SelectContent>
          </Select>
        </SettingRow>

        <SettingRow label={t("desktop.camera.fps")} description={applies("video.fps")} disabledReason={sessionReason}>
          <Select value={fpsList.includes(fps) ? String(fps) : undefined} onValueChange={onFps} disabled={!connected}>
            <SelectTrigger aria-label={t("desktop.camera.fps")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
            <SelectContent>
              {fpsList.map((option) => (
                <SelectItem key={option} value={String(option)}>{option}</SelectItem>
              ))}
            </SelectContent>
          </Select>
        </SettingRow>

        <SettingRow label={t("desktop.camera.bitrateAuto")} description={applies("video.bitrateAuto")} disabledReason={sessionReason}>
          <Switch aria-label={t("desktop.camera.bitrateAuto")} checked={autoOn} disabled={!connected} onCheckedChange={onAuto} />
        </SettingRow>

        <SettingRow label={t("desktop.camera.bitrate")} description={applies("video.bitrateKbps")} disabledReason={bitrateReason}>
          <div className="flex w-44 items-center gap-2">
            <Slider
              aria-label={t("desktop.camera.bitrate")}
              value={[slider.value]}
              min={2}
              max={20}
              step={0.5}
              disabled={bitrateDisabled}
              onValueChange={([mbps]) => slider.change(mbps ?? 2)}
            />
            <span className="w-16 shrink-0 text-right text-xs text-text-muted">{t("common.units.mbps", { value: slider.value.toFixed(1) })}</span>
          </div>
        </SettingRow>
      </section>
    </>
  );
}