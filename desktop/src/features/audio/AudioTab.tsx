import { useState } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { SettingRow } from "@/components/SettingRow";
import { Slider } from "@/components/ui/slider";
import { Switch } from "@/components/ui/switch";
import { TooltipProvider } from "@/components/ui/tooltip";
import { useDebouncedCommit } from "@/features/camera/useDebouncedCommit";
import { appStore, type AppStore } from "@/store";
import { selectAudioEnabled, setAudioDelay, setAudioEnabled, setAudioGain } from "./audio-api";
import { CableStatus } from "./CableStatus";
import { useCableCheck } from "./useCableCheck";

const GAIN_WARN_PERCENT = 150;

export function AudioTab({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t } = useTranslation();
  const connected = useStore(store, (state) => state.connection.state === "connected");
  const enabled = useStore(store, selectAudioEnabled);
  const rejections = useStore(store, (state) => state.recentRejections);
  const audio = useStore(store, (state) => state.audio);
  const [asked, setAsked] = useState<{ count: number; notSent: boolean } | null>(null);
  useCableCheck(store);

  const rejected = asked !== null && rejections.slice(asked.count).some((item) => item.key === "audio.enabled");
  const errorKey = asked?.notSent ? "notSent" : rejected ? "rejected" : null;
  const noSession = connected ? undefined : t("desktop.camera.noSession");

  const onToggle = (checked: boolean) => {
    const count = store.getState().recentRejections.length;
    setAsked({ count, notSent: false });
    void setAudioEnabled(checked, store).then((sent) => {
      if (!sent) setAsked({ count, notSent: true });
    });
  };

  const gain = useDebouncedCommit(
    Math.round((audio?.gain ?? 1) * 100),
    (percent) => void setAudioGain(percent / 100, store).catch(() => {}),
    150,
  );
  const delay = useDebouncedCommit(
    audio?.delayMs ?? 0,
    (ms) => void setAudioDelay(ms, store).catch(() => {}),
    150,
  );

  return (
    <TooltipProvider>
      <div data-testid="audio-tab" className="space-y-5 p-4">
        <h2 className="text-base font-semibold">{t("desktop.tabs.audio")}</h2>
        <section aria-labelledby="audio-input-heading" className="space-y-3">
          <h3 id="audio-input-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
            {t("desktop.audio.enabled")}
          </h3>
          <SettingRow label={t("desktop.audio.enabled")} disabledReason={noSession}>
            <Switch
              aria-label={t("desktop.audio.enabled")}
              checked={enabled}
              disabled={!connected}
              onCheckedChange={onToggle}
            />
          </SettingRow>
          {errorKey && (
            <p role="alert" className="text-xs text-warn">{t(`desktop.audio.error.${errorKey}`)}</p>
          )}
          <SettingRow label={t("desktop.audio.gain")}>
            <div className="flex w-44 items-center gap-2">
              <Slider
                aria-label={t("desktop.audio.gain")}
                value={[gain.value]}
                min={0}
                max={200}
                step={5}
                onValueChange={([percent]) => gain.change(percent ?? 100)}
              />
              <span className="w-12 shrink-0 text-right text-xs text-text-muted">
                {t("desktop.audio.gainValue", { value: gain.value })}
              </span>
            </div>
          </SettingRow>
          {gain.value > GAIN_WARN_PERCENT && (
            <p role="status" className="text-xs text-warn">{t("desktop.audio.gainWarn")}</p>
          )}
          <SettingRow label={t("desktop.audio.delay")} description={t("desktop.audio.delayHint")}>
            <div className="flex w-44 items-center gap-2">
              <Slider
                aria-label={t("desktop.audio.delay")}
                value={[delay.value]}
                min={0}
                max={500}
                step={5}
                onValueChange={([ms]) => delay.change(ms ?? 0)}
              />
              <span className="w-14 shrink-0 text-right text-xs text-text-muted">
                {t("common.units.ms", { value: delay.value })}
              </span>
            </div>
          </SettingRow>
        </section>
        <CableStatus audio={audio} />
      </div>
    </TooltipProvider>
  );
}
