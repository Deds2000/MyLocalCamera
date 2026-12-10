import { useEffect, useId } from "react";
import { Usb } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { Switch } from "@/components/ui/switch";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { useAdbStatus } from "@/hooks/useAdbStatus";
import { cn } from "@/lib/utils";
import { appStore, type AppStore } from "@/store";
import { AdbMissingCard } from "./AdbMissingCard";
import { UsbDeviceRow } from "./UsbDeviceRow";

interface UsbDeviceListProps {
  store?: StoreApi<AppStore>;
}

/**
 * Seção "Aparelhos USB" (§2.6.1): lista de aparelhos com estados do ADB,
 * estado vazio com dica de depuração USB + driver do fabricante e interruptor
 * "Conectar automaticamente ao plugar" (F5-T11, padrão desligado; o backend
 * dispara o fluxo quando um aparelho conhecido volta como `device`). Sem ADB
 * verificável, mostra o cartão explicativo de F5-T01.
 */
export function UsbDeviceList({ store = appStore }: UsbDeviceListProps) {
  const { t } = useTranslation();
  const titleId = useId();
  const usb = useAdbStatus(store);
  const devices = useStore(store, (state) => state.usb.devices);
  const devicesLoaded = useStore(store, (state) => state.usb.devicesLoaded);
  const usbAutoConnect = useStore(store, (state) => state.settings.usbAutoConnect);
  // F5-T05: ciclo de vida (evento `usb-lifecycle`) — entradas cujo aparelho já
  // saiu da lista do tracker viram linha fantasma ("Reconectando"/"Aparelho
  // removido") até o aparelho voltar como `device`.
  const lifecycle = useStore(store, (state) => state.usb.lifecycle);
  const ghosts = Object.entries(lifecycle).filter(
    ([serialShort]) => !devices.some((device) => device.serialShort === serialShort),
  );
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
      ) : devices.length === 0 && ghosts.length === 0 ? (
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
          {ghosts.map(([serialShort, state]) => (
            <li
              key={serialShort}
              data-testid="usb-lifecycle-row"
              data-lifecycle={state}
              className="rounded-lg border border-glass-border bg-glass p-3 opacity-70"
            >
              <div className="flex items-center justify-between gap-3">
                <div className="min-w-0">
                  <p className="truncate text-sm font-medium text-text">
                    {t("desktop.usb.deviceName")}
                  </p>
                  <p className="truncate text-xs text-text-muted">
                    {t("desktop.usb.serial", { serial: serialShort })}
                  </p>
                </div>
                <span
                  data-testid="usb-device-badge"
                  className="inline-flex shrink-0 items-center gap-1.5 rounded-full border border-glass-border px-2 py-0.5 text-xs text-text"
                >
                  <span
                    aria-hidden="true"
                    className={cn("h-1.5 w-1.5 rounded-full", state === "reconnecting" ? "bg-warn" : "bg-text-muted")}
                  />
                  {state === "reconnecting"
                    ? t("desktop.usb.reconnecting")
                    : t("desktop.usb.deviceRemoved")}
                </span>
              </div>
            </li>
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
                <Switch
                  aria-labelledby={`${titleId}-auto`}
                  data-testid="usb-auto-connect-switch"
                  checked={usbAutoConnect}
                  onCheckedChange={(checked) => {
                    void store.getState().setUsbAutoConnectEnabled(checked);
                  }}
                />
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
