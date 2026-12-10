import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { HealthIndicator } from "@/components/HealthIndicator";
import { useAdbStatus } from "@/hooks/useAdbStatus";
import { tauri, type TauriClient } from "@/lib/tauri";
import { VcamIndicator } from "@/features/vcam/VcamIndicator";
import { appStore, selectHealth, type AppStore } from "@/store";
import { HealthPopover } from "./HealthPopover";

const futureKinds = ["mic"] as const;
type ServerState = "listening" | "altPort" | "failed";

export function HealthBar({ store = appStore, client = tauri }: { store?: StoreApi<AppStore>; client?: TauriClient }) {
  const { t } = useTranslation();
  const health = useStore(store, selectHealth);
  const usb = useAdbStatus(store);
  const [open, setOpen] = useState(false);
  const triggerRef = useRef<HTMLButtonElement>(null);
  const server = health.data?.server;
  const state: ServerState = server?.state === "listening" ? "listening" : server?.state === "altPort" ? "altPort" : "failed";
  const port = server?.effectivePort ?? server?.port ?? 0;
  const detail = state === "listening" ? t("desktop.health.server.ok", { port }) : state === "altPort" ? t("desktop.health.server.altPort", { port }) : t("desktop.health.server.down");
  const serverLabel = state === "altPort" ? `${t("desktop.health.label.server")} ${detail}` : detail;
  // F5-T06: indicador Descoberta. Ativa → ok "Visível na rede"; indisponível → warn
  // "Descoberta indisponível" (o QR/IP continuam funcionando pelo indicador do servidor).
  const discovery = health.data?.discovery;
  const discoveryState =
    discovery?.state === "active" ? "ok" : discovery?.state === "unavailable" ? "warn" : "muted";
  const discoveryDetail =
    discovery?.state === "active"
      ? t("desktop.health.discovery.ok")
      : discovery?.state === "unavailable"
        ? t("desktop.health.discovery.off")
        : t("desktop.health.label.discovery");
  const close = useCallback(() => {
    setOpen(false);
    triggerRef.current?.focus();
  }, []);

  const retry = () => {
    const state = store.getState();
    if (state.health.data === null) void state.loadHealth();
    else void state.restartServer();
  };

  useEffect(() => {
    if (health.data === null && !health.loading && health.errorCode === null) void store.getState().loadHealth();
  }, [health.data, health.loading, health.errorCode, store]);

  return (
    <div role="group" data-testid="health-bar" aria-label={t("desktop.health.aria.bar")} className="relative flex h-8 min-w-0 items-center gap-1 px-2">
      <div className="relative min-w-0 shrink">
        <HealthIndicator
          kind="server"
          state={state === "listening" ? "ok" : state === "altPort" ? "warn" : "danger"}
          detail={detail}
          onClick={() => setOpen((current) => !current)}
          aria-label={serverLabel}
          aria-expanded={open}
          aria-haspopup="dialog"
          aria-controls="health-server-popover"
          buttonRef={triggerRef}
          className="max-w-full"
        />
        {open && <HealthPopover state={state} port={port} health={health} onRetry={retry} onClose={close} triggerRef={triggerRef} />}
      </div>
      <VcamIndicator client={client} />
      {/* ADB (F5-T01): encontrado mostra a versão; ausente/invalido, ajuda. */}
      <HealthIndicator
        kind="adb"
        state={usb.adbStatus?.state === "found" ? "ok" : "muted"}
        detail={
          usb.adbStatus?.state === "found"
            ? t("desktop.health.adb.ok", { version: usb.adbStatus.version })
            : usb.adbStatus
              ? t("desktop.health.adb.missing")
              : t("desktop.health.label.adb")
        }
        onClick={() => store.getState().setActiveTab("settings")}
        aria-label={t("desktop.health.label.adb")}
      />
      {/* Descoberta (F5-T06): anúncio mDNS ativo/indisponível; QR/IP continuam. */}
      <HealthIndicator
        kind="discovery"
        state={discoveryState}
        detail={discoveryDetail}
        className="min-w-0 flex-1 justify-center"
      />
      {futureKinds.map((kind) => (
        <HealthIndicator key={kind} kind={kind} state="muted"
          detail={t("desktop.health.soonItem", { item: t(`desktop.health.label.${kind}`), soon: t("desktop.health.soon") })}
          className="min-w-0 flex-1 justify-center" />
      ))}
    </div>
  );
}
