import { useState } from "react";
import { useTranslation } from "react-i18next";
import { SettingRow } from "@/components/SettingRow";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { tauri } from "@/lib/tauri";

type OutputFit = "contain" | "cover";

/**
 * F6-T05: ajuste da saída da prévia (Conter/Preencher). Só PC — não vai ao
 * celular nem ao STATE. A persistência (sobreviver a reinícios) é F6-T10.
 */
export function OutputFitRow() {
  const { t } = useTranslation();
  const [fit, setFit] = useState<OutputFit>("contain");

  const onChange = (value: string) => {
    if (value !== "contain" && value !== "cover") return;
    setFit(value);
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