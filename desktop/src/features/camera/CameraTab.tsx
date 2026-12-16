import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { SettingRow } from "@/components/SettingRow";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import { TooltipProvider } from "@/components/ui/tooltip";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { appStore, type AppStore } from "@/store";
import type { UserRotation } from "@/store/ui";
import { selectMirror, selectRotation, setMirror, setRotation } from "@/features/camera/presentation";

const rotations: UserRotation[] = [0, 90, 180, 270];

export function CameraTab({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t } = useTranslation();
  const mirror = useStore(store, selectMirror);
  const rotation = useStore(store, selectRotation);
  const connected = useStore(store, (state) => state.connection.state === "connected");
  const phase6 = t("desktop.settings.disabled.phase6");
  const phase7 = t("desktop.settings.disabled.phase7");

  return (
    <TooltipProvider>
    <div data-testid="camera-tab" className="space-y-5 p-4">
      <h2 className="text-base font-semibold">{t("desktop.tabs.camera")}</h2>

      <section aria-labelledby="camera-source-heading" className="space-y-3">
        <h3 id="camera-source-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.camera.source")}
        </h3>
        <SettingRow label={t("desktop.camera.source")} disabledReason={phase6}>
          <Select disabled>
            <SelectTrigger aria-label={t("desktop.camera.source")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="back">{t("desktop.preview.dualBack")}</SelectItem>
              <SelectItem value="front">{t("desktop.preview.dualFront")}</SelectItem>
              <SelectItem value="dual">{t("desktop.camera.sourceDual")}</SelectItem>
            </SelectContent>
          </Select>
        </SettingRow>
        <SettingRow label={t("desktop.camera.dualOutput")} disabledReason={phase7}>
          <Select disabled>
            <SelectTrigger aria-label={t("desktop.camera.dualOutput")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="separate">{t("desktop.camera.dualSeparate")}</SelectItem>
              <SelectItem value="pip">{t("desktop.camera.dualPip")}</SelectItem>
            </SelectContent>
          </Select>
        </SettingRow>
        <SettingRow label={t("desktop.camera.pipPosition")} disabledReason={phase7}>
          <Select disabled>
            <SelectTrigger aria-label={t("desktop.camera.pipPosition")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
            <SelectContent />
          </Select>
        </SettingRow>
        <SettingRow label={t("desktop.camera.pipSize")} disabledReason={phase7}>
          <Select disabled>
            <SelectTrigger aria-label={t("desktop.camera.pipSize")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
            <SelectContent />
          </Select>
        </SettingRow>
      </section>

      <section aria-labelledby="camera-quality-heading" className="space-y-3">
        <h3 id="camera-quality-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.camera.quality")}
        </h3>
        {([
          ["resolution", t("desktop.camera.resolution")],
          ["fps", t("desktop.camera.fps")],
          ["bitrate", t("desktop.camera.bitrate")],
        ] as const).map(([key, label]) => (
          <SettingRow key={key} label={label} disabledReason={phase6}>
            <Select disabled>
              <SelectTrigger aria-label={label} className="w-28">
                <SelectValue placeholder="—" />
              </SelectTrigger>
              <SelectContent />
            </Select>
          </SettingRow>
        ))}
      </section>

      <section aria-labelledby="camera-image-heading" className="space-y-3">
        <h3 id="camera-image-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.camera.image")}
        </h3>
        <SettingRow
          label={t("desktop.camera.mirror")}
          description={t("desktop.camera.appliedOnPc")}
        >
          <Switch
            aria-label={t("desktop.camera.mirror")}
            checked={mirror}
            disabled={!connected}
            onCheckedChange={(checked) => void setMirror(checked, store)}
          />
        </SettingRow>
        <SettingRow
          label={t("desktop.camera.rotation")}
          description={t("desktop.camera.appliedOnPc")}
        >
          <ToggleGroup
            type="single"
            value={String(rotation)}
            disabled={!connected}
            aria-label={t("desktop.camera.rotation")}
            onValueChange={(value) => {
              if (rotations.some((option) => String(option) === value)) {
                void setRotation(Number(value) as UserRotation, store);
              }
            }}
            className="gap-0 rounded-md border border-input"
          >
            {rotations.map((rotation) => (
              <ToggleGroupItem
                key={rotation}
                value={String(rotation)}
                aria-label={`${rotation}°`}
                className="h-8 min-w-8 rounded-none px-1.5 first:rounded-l-md last:rounded-r-md"
              >
                {rotation}°
              </ToggleGroupItem>
            ))}
          </ToggleGroup>
        </SettingRow>
      </section>
    </div>
    </TooltipProvider>
  );
}
