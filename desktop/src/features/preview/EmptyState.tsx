import { Usb, Wifi } from "lucide-react";
import { useTranslation } from "react-i18next";
import { PairingQrCard } from "@/features/connection/PairingQrCard";
import { UsbDeviceList } from "@/features/connection/usb/UsbDeviceList";

/** Estado vazio (§2.3): título + duas formas de conectar — QR (Wi-Fi) e cabo USB. */
export function EmptyState() {
  const { t } = useTranslation();

  return (
    <div
      data-testid="preview-empty-state"
      className="m-auto flex w-full max-w-3xl flex-col items-center gap-5 py-2 text-center"
    >
      <div className="space-y-1">
        <h2 className="text-xl font-semibold tracking-tight">{t("desktop.empty.title")}</h2>
        <p className="text-sm text-text-muted">{t("desktop.empty.subtitle")}</p>
      </div>
      <div className="grid w-full gap-4 sm:grid-cols-2">
        <section className="flex min-w-0 flex-col items-center gap-3 rounded-xl border border-glass-border bg-glass p-4">
          <Wifi className="size-5 text-text-muted" aria-hidden="true" />
          <PairingQrCard showCode={false} compact showInterfaceSelector={false} />
        </section>
        <section className="flex min-w-0 flex-col gap-3 rounded-xl border border-glass-border bg-glass p-4 text-left">
          <div className="flex items-center justify-center gap-2 text-xs text-text-muted">
            <Usb className="size-5" aria-hidden="true" />
            <span>{t("desktop.empty.usbSeparator")}</span>
          </div>
          <UsbDeviceList />
        </section>
      </div>
    </div>
  );
}
