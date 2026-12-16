import { useState } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import { appStore } from "@/store";
import { defaultPrefs, loadPrefs, savePrefs } from "@/store/device-prefs";
import { SettingRow } from "@/components/SettingRow";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { tauri } from "@/lib/tauri";

type OutputFit = "contain" | "cover";

/**
 * F6-T05: ajuste da saída da prévia (Conter/Preencher). Só PC — não vai ao
 * celular nem ao STATE. Lembrado por aparelho (F6-T10).
 */
export function OutputFitRow() {
  const { t } = useTranslation();
  const deviceId = useStore(appStore, (state) => state.connection.device?.deviceId);
  const [chosen, setChosen] = useState<{ deviceId: string | undefined; fit: OutputFit } | null>(null);
  const fit: OutputFit =
    chosen && chosen.deviceId === deviceId ? chosen.fit : ((deviceId && loadPrefs(deviceId)?.fit) || "contain");

  const onChange = (value: string) => {
    if (value !== "contain" && value !== "cover") return;
    setChosen({ deviceId, fit: value });
    if (deviceId) savePrefs(deviceId, { ...(loadPrefs(deviceId) ?? defaultPrefs), fit: value });
    void tauri.invoke("set_output_fit", { fit: value });
  };

  return (
    <SettingRow label={t("desktop.camera.fit")} description={t("desktop.camera.appliedOnPc")}>
      <ToggleGroup
        type="single"
        value={fit}
        aria-label={t("desktop.camera.fit")}
        onValueChange={onChange}
        className="gap-0 rounded-md border border-input"
      >
        <ToggleGroupItem
          value="contain"
          aria-label={t("desktop.camera.fitContain")}
          className="h-8 rounded-none px-2 text-xs first:rounded-l-md last:rounded-r-md"
        >
          {t("desktop.camera.fitContain")}
        </ToggleGroupItem>
        <ToggleGroupItem
          value="cover"
          aria-label={t("desktop.camera.fitCover")}
          className="h-8 rounded-none px-2 text-xs first:rounded-l-md last:rounded-r-md"
        >
          {t("desktop.camera.fitCover")}
        </ToggleGroupItem>
      </ToggleGroup>
    </SettingRow>
  );
}