import { useTranslation } from "react-i18next";
import type { AudioInfo } from "@/store/audio";

/** Linha de estado do VB-CABLE (§2.6.3); o passo a passo aparece quando ele não está instalado. */
export function CableStatus({ audio }: { audio: AudioInfo | null }) {
  const { t } = useTranslation();
  const missing = audio !== null && (audio.cablePresent === false || audio.state === "cable_missing");
  const status = audio === null
    ? "unknown"
    : missing
      ? "missing"
      : audio.state === "output_lost"
        ? "outputLost"
        : audio.state === "playing"
          ? "playing"
          : "present";

  return (
    <section aria-labelledby="audio-cable-heading" className="space-y-3">
      <h3 id="audio-cable-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
        {t("desktop.audio.cable.status")}
      </h3>
      <p data-testid="audio-cable-status" data-status={status} className="text-sm">
        {t(`desktop.audio.cable.state.${status}`)}
      </p>
      {missing && (
        <div role="note" className="space-y-1 rounded-md border border-warn p-3 text-xs">
          <p className="font-semibold">{t("desktop.audio.cable.missingTitle")}</p>
          <p>{t("desktop.audio.cable.missingStep1")}</p>
          <p>{t("desktop.audio.cable.missingStep2")}</p>
          <p className="text-text-muted">{t("desktop.audio.cable.check")}</p>
        </div>
      )}
    </section>
  );
}
