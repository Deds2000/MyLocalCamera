import { useTranslation } from "react-i18next";
import { SettingRow } from "@/components/SettingRow";
import { Select, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import { TooltipProvider } from "@/components/ui/tooltip";

function LevelMeter({ label }: { label: string }) {
  return (
    <div
      role="img"
      aria-label={label}
      data-testid="audio-level-meter"
      className="flex h-8 items-end gap-1 px-1 opacity-50"
    >
      {[2, 3, 4, 3, 2].map((height, index) => (
        <span key={index} className="w-1.5 rounded-t-sm bg-text-muted" style={{ height: `${height * 4}px` }} />
      ))}
    </div>
  );
}

export function AudioTab() {
  const { t } = useTranslation();
  const reason = t("desktop.settings.disabled.phase8");

  return (
    <TooltipProvider>
    <div data-testid="audio-tab" className="space-y-5 p-4">
      <h2 className="text-base font-semibold">{t("desktop.tabs.audio")}</h2>
      <section aria-labelledby="audio-input-heading" className="space-y-3">
        <h3 id="audio-input-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.audio.enabled")}
        </h3>
        <SettingRow label={t("desktop.audio.enabled")} disabledReason={reason}>
          <Switch aria-label={t("desktop.audio.enabled")} disabled checked={false} />
        </SettingRow>
        <SettingRow label={t("desktop.audio.level")} disabledReason={reason}>
          <LevelMeter label={t("desktop.audio.level")} />
        </SettingRow>
        <SettingRow label={t("desktop.audio.gain")} disabledReason={reason}>
          <input
            aria-label={t("desktop.audio.gain")}
            type="range"
            min="0"
            max="100"
            value="0"
            disabled
            readOnly
            className="w-24 accent-text-muted"
          />
        </SettingRow>
        <SettingRow
          label={t("desktop.audio.delay")}
          description={t("desktop.audio.delayHint")}
          disabledReason={reason}
        >
          <input
            aria-label={t("desktop.audio.delay")}
            type="range"
            min="0"
            max="100"
            value="0"
            disabled
            readOnly
            className="w-24 accent-text-muted"
          />
        </SettingRow>
        <SettingRow label={t("desktop.audio.output")} disabledReason={reason}>
          <Select disabled>
            <SelectTrigger aria-label={t("desktop.audio.output")} className="w-28">
              <SelectValue placeholder="—" />
            </SelectTrigger>
          </Select>
        </SettingRow>
      </section>
      <section aria-labelledby="audio-output-heading" className="space-y-3">
        <h3 id="audio-output-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.audio.virtualMic")}
        </h3>
        <SettingRow label={t("desktop.audio.virtualMicStatus")} disabledReason={reason}>
          <span className="text-xs text-text-muted">—</span>
        </SettingRow>
      </section>
    </div>
    </TooltipProvider>
  );
}
