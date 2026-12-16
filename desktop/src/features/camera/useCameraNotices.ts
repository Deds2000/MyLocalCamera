// F6-T03: mostra o toast de aviso da câmera (código da store → texto i18n).
// Código fora de componente não chama `t()`; o aviso nasce na store e
// este hook (dentro da árvore, com I18nextProvider) vira toast.
import { useEffect } from "react";
import { useTranslation } from "react-i18next";
import { toast } from "sonner";
import { useStore } from "zustand";
import { appStore } from "@/store";

export function useCameraNotices(store = appStore): void {
  const { t } = useTranslation();
  const notice = useStore(store, (state) => state.cameraNotice);
  useEffect(() => {
    if (notice === null) return;
    toast.warning(t(`desktop.toast.${notice.code}`), { id: `camera-${notice.code}` });
  }, [notice, t]);
}
