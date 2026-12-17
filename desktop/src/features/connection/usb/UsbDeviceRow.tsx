import { Loader2 } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { Button } from "@/components/ui/button";
import { cn } from "@/lib/utils";
import { appStore, type AppStore, type UsbDevice } from "@/store";

const DOT_COLOR: Record<string, string> = {
  device: "bg-ok",
  unauthorized: "bg-warn",
};

/** Código de erro de `adb_connect` (F5-T03/F5-T05) → chave i18n em `desktop.usb.errors`. */
const ERROR_KEY: Record<string, string> = {
  usb_window_failed: "usbWindowFailed",
  reverse_failed: "reverseFailed",
  reverse_port_busy: "reversePortBusy",
  am_start_failed: "amStartFailed",
  adb_timeout: "adbTimeout",
  device_not_found: "deviceNotFound",
  invalid_serial: "invalidSerial",
  device_locked_or_asleep: "deviceLockedOrAsleep",
  device_not_paired: "deviceNotPaired",
};

interface UsbDeviceRowProps {
  device: UsbDevice;
  store?: StoreApi<AppStore>;
}

/**
 * Linha da lista "Aparelhos USB" (§2.6.1): nome/serial curto, badge de estado
 * e ação. Erro de `adb_connect` aparece aqui, não em toast (§2.8.4).
 */
export function UsbDeviceRow({ device, store = appStore }: UsbDeviceRowProps) {
  const { t } = useTranslation();
  const connecting = useStore(store, (state) => state.usb.connectingSerial === device.serialShort);
  const errorCode = useStore(store, (state) =>
    state.usb.connectError?.serialShort === device.serialShort ? state.usb.connectError.code : null,
  );
  // F5-T05: aparelho que saiu do tracker fica "Reconectando" até voltar (ou
  // "Aparelho removido" no prazo) — o evento do ciclo de vida prevalece.
  const lifecycle = useStore(store, (state) => state.usb.lifecycle[device.serialShort] ?? null);
  const ready = device.state === "device";
  const name = device.model ?? device.product ?? t("desktop.usb.deviceName");
  const badge = connecting
    ? t("desktop.usb.connecting")
    : lifecycle === "reconnecting"
      ? t("desktop.usb.reconnecting")
      : ready
        ? t("desktop.adb.ready")
        : device.state === "unauthorized"
          ? t("desktop.adb.unauthorized")
          : device.state === "offline"
            ? t("desktop.adb.offline")
            : device.state; // estado fora da tabela: código cru do adb (ex.: no_permissions)
  const dot =
    lifecycle === "reconnecting" ? "bg-warn" : (DOT_COLOR[device.state] ?? "bg-text-muted");

  return (
    <li data-testid="usb-device-row" data-state={device.state} className="rounded-lg border border-glass-border bg-glass p-3">
      <div className="flex items-center justify-between gap-3">
        <div className="min-w-0">
          <p className="truncate text-sm font-medium text-text">{name}</p>
          <p className="truncate text-xs text-text-muted">
            {t("desktop.usb.serial", { serial: device.serialShort })}
          </p>
        </div>
        <div className="flex shrink-0 items-center gap-2">
          <span
            data-testid="usb-device-badge"
            className="inline-flex items-center gap-1.5 rounded-full border border-glass-border px-2 py-0.5 text-xs text-text"
          >
            <span aria-hidden="true" className={cn("h-1.5 w-1.5 rounded-full", connecting ? "bg-brand" : dot)} />
            {badge}
          </span>
          {connecting ? (
            <span role="status" aria-label={t("desktop.usb.connecting")} data-testid={`usb-connecting-${device.serialShort}`}>
              <Loader2 aria-hidden="true" className="size-4 animate-spin text-text-muted" />
            </span>
          ) : (
            <Button
              type="button"
              size="sm"
              disabled={!ready}
              data-testid={`usb-connect-${device.serialShort}`}
              onClick={() => {
                void store.getState().connectUsbDevice(device.serialShort);
              }}
            >
              {t("desktop.connection.connect")}
            </Button>
          )}
        </div>
      </div>
      {device.state === "unauthorized" && !connecting && (
        <p className="mt-2 text-xs text-text-muted">{t("desktop.adb.unauthorizedHelp")}</p>
      )}
      {errorCode !== null && !connecting && (
        <p role="alert" data-testid="usb-connect-error" className="mt-2 text-xs text-danger">
          {t(`desktop.usb.errors.${ERROR_KEY[errorCode] ?? "generic"}`)}
        </p>
      )}
    </li>
  );
}
