import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { HealthIndicator, type HealthState } from "@/components/HealthIndicator";
import { appStore, type AppStore } from "@/store";
import { selectAudioEnabled } from "./audio-api";

/** Indicador Áudio do rodapé (§2.7): desligado / VB-CABLE ausente / pronto / tocando / erro de saída. */
export function AudioIndicator({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t } = useTranslation();
  const enabled = useStore(store, selectAudioEnabled);
  const audio = useStore(store, (state) => state.audio);

  let state: HealthState = "muted";
  let key = "off";
  if (enabled && audio !== null) {
    if (audio.state === "cable_missing" || audio.cablePresent === false) {
      state = "warn";
      key = "cableMissing";
    } else if (audio.state === "output_lost") {
      state = "danger";
      key = "outputLost";
    } else if (audio.state === "playing") {
      state = "ok";
      key = "playing";
    } else {
      state = "ok";
      key = "ready";
    }
  }

  return (
    <HealthIndicator
      kind="audio"
      state={state}
      detail={t(`desktop.health.audio.${key}`)}
      aria-label={t("desktop.health.label.audio")}
      onClick={state === "muted" ? undefined : () => store.getState().setActiveTab("audio")}
      className="min-w-0 flex-1 justify-center"
    />
  );
}
