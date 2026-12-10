import { useEffect, useId } from "react";
import { Usb } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { Switch } from "@/components/ui/switch";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { useAdbStatus } from "@/hooks/useAdbStatus";
import { appStore, type AppStore } from "@/store";
import { AdbMissingCard } from "./AdbMissingCard";
import { UsbDeviceRow } from "./UsbDeviceRow";

interface UsbDeviceListProps {
  store?: StoreApi<AppStore>;
}

/**
 * Seção "Aparelhos USB" (§2.6.1): lista de aparelhos com estados do ADB,
 * estado vazio com dica de depuração USB + driver do fabricante e interruptor
 * "Conectar automaticamente ao plugar" (somente visual, desabilitado até
 * F5-T11). Sem ADB verificável, mostra o cartão explicativo de F5-T01.
 */
export function UsbDeviceList({ store = appStore }: UsbDeviceListProps) {
  const { t } = useTranslation();
  const titleId = useId();
  const usb = useAdbStatus(store);
  const devices = useStore(store, (state) => state.usb.devices);
  const devicesLoaded = useStore(store, (state) => state.usb.devicesLoaded);
  const adbMissing = usb.adbStatus?.state === "absent" || usb.adbStatus?.state === "adb_config_invalid";

  // Carga inicial idempotente (o hook de eventos também chama; o guard evita
  // repetir a cada montagem). Mesmo padrão do ConnectionTab para connectionInfo.
  useEffect(() => {
    if (!devicesLoaded) void store.getState().loadUsbDevices();
  }, [devicesLoaded, store]);

  return (
    <section aria-labelledby={titleId} data-testid="usb-device-list" className="space-y-3 text-left">
      <h3 id={titleId} className="text-sm font-semibold">
        {t("desktop.connection.usbTitle")}
      </h3>
      {adbMissing ? (
        <AdbMissingCard store={store} />
      ) : devices.length === 0 ? (
        <div data-testid="usb-empty-card" className="rounded-lg border border-glass-border bg-glass p-3">
          <div className="flex items-start gap-2 text-sm text-text-muted">
            <Usb className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
            <p>{t("desktop.empty.usbHint")}</p>
          </div>
          <p className="mt-2 pl-6 text-xs text-text-muted">{t("desktop.usb.driverHint")}</p>
        </div>
      ) : (
        <ul data-testid="usb-device-rows" className="space-y-2">
          {devices.map((device) => (
            <UsbDeviceRow key={device.serialShort} device={device} store={store} />
          ))}
        </ul>
      )}
      <div className="flex items-center justify-between gap-3 border-t border-glass-border pt-3">
        <span id={`${titleId}-auto`} className="text-xs text-text-muted">
          {t("desktop.connection.usbAuto")}
        </span>
        <TooltipProvider>
          <Tooltip>
            <TooltipTrigger asChild>
              <span tabIndex={0} aria-describedby={`${titleId}-auto-help`}>
                <Switch aria-labelledby={`${titleId}-auto`} disabled checked={false} />
              </span>
            </TooltipTrigger>
            <TooltipContent id={`${titleId}-auto-help`}>
              {t("desktop.connection.usbAutoHelp")}
            </TooltipContent>
          </Tooltip>
        </TooltipProvider>
      </div>
    </section>
  );
}
