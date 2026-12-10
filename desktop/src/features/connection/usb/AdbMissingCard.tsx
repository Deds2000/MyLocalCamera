import { Usb } from "lucide-react";
import { useTranslation } from "react-i18next";
import { Button } from "@/components/ui/button";
import type { StoreApi } from "zustand/vanilla";
import { appStore, type AppStore } from "@/store";

interface AdbMissingCardProps {
  store?: StoreApi<AppStore>;
}

/**
 * Cartão "ADB ausente" (§2.6.1): mensagem explicativa de F5-T01 e atalho para
 * Ajustes. Sem botão de download — o app não instala o platform-tools
 * (Decisão do usuário 2026-12-09).
 */
export function AdbMissingCard({ store = appStore }: AdbMissingCardProps) {
  const { t } = useTranslation();
  return (
    <div data-testid="adb-missing-card" className="space-y-3 rounded-lg border border-glass-border bg-glass p-3">
      <div className="flex items-start gap-2 text-sm text-text-muted">
        <Usb className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
        <p>{t("desktop.adb.missing")}</p>
      </div>
      <Button
        type="button"
        variant="outline"
        size="sm"
        className="ml-6"
        onClick={() => store.getState().setActiveTab("settings")}
      >
        {t("desktop.health.openSettings")}
      </Button>
    </div>
  );
}
