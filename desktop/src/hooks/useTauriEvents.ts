import { useEffect } from "react";
import type { UnlistenFn } from "@tauri-apps/api/event";
import type { TauriClient } from "@/lib/tauri";
import { appStore, type AppStore, type CameraStateEvent } from "@/store";
import type { AudioEvent } from "@/store/audio";
import type { StoreApi } from "zustand/vanilla";
import { tauri } from "@/lib/tauri";

/** The sole UI subscription point for Tauri events used by the UI. */
export function useTauriEvents(
  client: TauriClient = tauri,
  store: StoreApi<AppStore> = appStore,
): void {
  useEffect(() => {
    let disposed = false;
    let lastSessionId: string | null = null;
    const unlisteners: UnlistenFn[] = [];
    const subscribe = async () => {
      const subscriptions: Array<() => Promise<UnlistenFn>> = [
        () => client.onHealthChanged((event) => store.getState().applyHealthEvent(event)),
        () => client.onConnection((event) => {
          // F6-T03: sessão nova (outro sessionId em "streaming") zera o
          // espelho/pendências do STATE da câmera antes de aplicar.
          if (event.state === "streaming" && event.sessionId && event.sessionId !== lastSessionId) {
            lastSessionId = event.sessionId;
            store.getState().resetCameraSession();
            // F6-T05: as caps do aparelho chegam no SessionStarted; popular as opções de resolução/fps.
            store.getState().setCameraCaps(event.caps?.cameras ?? []);
          }
          store.getState().applyConnectionEvent(event);
          store.getState().confirmTrustFromConnection(event);
        }),
        () => client.onStats((event) => {
          store.getState().applyStatsEvent(event);
          if (import.meta.env.DEV) {
            const sink = (window as Window & {
              __F3T10StatsEvent?: (timestampMs: number) => void;
            }).__F3T10StatsEvent;
            if (typeof sink === "function") {
              try {
                sink(performance.now());
              } catch {
                // Optional development instrumentation must not affect stats handling.
              }
            }
          }
        }),
        () => client.onPendingApproval((event) => store.getState().applyPendingApproval(event)),
        () => client.onAdbDevices((event) => store.getState().applyUsbDevices(event.devices)),
        () => client.onUsbLifecycle((event) => store.getState().applyUsbLifecycle(event)),
        () => client.onUsbAutoConnect((event) => {
          void store.getState().handleUsbAutoConnect(event.serialShort);
        }),
        () => client.listen<AudioEvent>("audio://state", (event) => store.getState().applyAudioEvent(event)),
        () => client.listen<CameraStateEvent>("session://state", (event) => {
          // F6-T03: o reducer devolve as rejeições deste STATE → toast.
          const rejected = store.getState().applyCameraState(event);
          if (rejected.length > 0) store.getState().notifyCamera("settingRejected");
        }),
      ];

      for (const [index, register] of subscriptions.entries()) {
        try {
          const unlisten = await register();
          if (disposed) unlisten();
          else {
            unlisteners.push(unlisten);
            if (index === 0) void store.getState().loadHealth();
          }
        } catch {
          if (!disposed) {
            store.getState().setConnectionError("EVENT_SUBSCRIPTION_FAILED");
            if (index === 0) void store.getState().loadHealth();
          }
        }
      }
    };

    void store.getState().loadTrustedDevices();
    void store.getState().loadConnectionInfo();
    void store.getState().loadUsbDevices();
    void subscribe();
    // F6-T03: pendências do SET expiram após PENDING_TIMEOUT_MS (2 s).
    const expiry = window.setInterval(() => store.getState().expireCameraPending(Date.now()), 250);

    return () => {
      disposed = true;
      window.clearInterval(expiry);
      unlisteners.forEach((unlisten) => unlisten());
    };
  }, [client, store]);
}
