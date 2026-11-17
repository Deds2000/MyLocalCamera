import { useCallback, useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { getCurrentWindow } from "@tauri-apps/api/window";
import {
  isPermissionGranted,
  requestPermission,
  sendNotification,
} from "@tauri-apps/plugin-notification";
import { ApprovalDialog } from "@/components/ApprovalDialog";
import { appStore, type AppStore } from "@/store";

export interface ApprovalWindowController {
  isMinimized: () => Promise<boolean>;
  unminimize: () => Promise<void>;
  show: () => Promise<void>;
  setFocus: () => Promise<void>;
}

export interface ApprovalNotificationController {
  isPermissionGranted: () => Promise<boolean>;
  requestPermission: () => Promise<string>;
  sendNotification: (options: { title: string; body: string }) => void;
}

interface ApprovalFlowProps {
  store?: StoreApi<AppStore>;
  windowController?: ApprovalWindowController;
  notifications?: ApprovalNotificationController;
}

const defaultWindowController: ApprovalWindowController = {
  isMinimized: () => getCurrentWindow().isMinimized(),
  unminimize: () => getCurrentWindow().unminimize(),
  show: () => getCurrentWindow().show(),
  setFocus: () => getCurrentWindow().setFocus(),
};

const defaultNotifications: ApprovalNotificationController = {
  isPermissionGranted,
  requestPermission,
  sendNotification,
};

export function ApprovalFlow({
  store = appStore,
  windowController = defaultWindowController,
  notifications = defaultNotifications,
}: ApprovalFlowProps) {
  const { t } = useTranslation();
  const pending = useStore(store, (state) => state.trust.pending);
  const action = useStore(store, (state) => state.trust.pendingAction);
  const errorCode = useStore(store, (state) => state.trust.errorCode);
  const [countdown, setCountdown] = useState({ requestId: null as number | null, seconds: 30 });
  const expirationSentFor = useRef<number | null>(null);
  const notificationAttemptedFor = useRef<number | null>(null);
  const pendingRequestId = pending?.requestId ?? null;
  const pendingTimeoutSeconds = pending?.timeoutS;
  const seconds = pending
    ? countdown.requestId === pending.requestId
      ? countdown.seconds
      : Math.max(1, pending.timeoutS)
    : 30;

  const reject = useCallback(() => {
    if (pending) void store.getState().rejectTrust(pending.requestId);
  }, [pending, store]);
  const approveOnce = useCallback(() => {
    if (pending) void store.getState().approveTrust(pending.requestId, "once");
  }, [pending, store]);
  const approveAlways = useCallback(() => {
    if (pending) void store.getState().approveTrust(pending.requestId, "always");
  }, [pending, store]);

  useEffect(() => {
    if (pendingRequestId === null || pendingTimeoutSeconds === undefined) return;

    const requestId = pendingRequestId;
    const timeoutSeconds = Math.max(1, pendingTimeoutSeconds);
    const deadline = Date.now() + timeoutSeconds * 1000;
    if (expirationSentFor.current !== requestId) expirationSentFor.current = null;

    const updateCountdown = () => {
      const remaining = Math.max(0, Math.ceil((deadline - Date.now()) / 1000));
      setCountdown({ requestId, seconds: remaining });
      if (remaining === 0 && expirationSentFor.current !== requestId) {
        expirationSentFor.current = requestId;
        void store.getState().rejectTrust(requestId);
      }
    };

    const initialUpdate = window.setTimeout(updateCountdown, 0);
    const interval = window.setInterval(updateCountdown, 250);
    return () => {
      window.clearTimeout(initialUpdate);
      window.clearInterval(interval);
    };
  }, [pendingRequestId, pendingTimeoutSeconds, store]);

  useEffect(() => {
    if (pendingRequestId === null || notificationAttemptedFor.current === pendingRequestId) return;
    const requestId = pendingRequestId;
    notificationAttemptedFor.current = requestId;

    const notifyIfMinimized = async () => {
      try {
        if (!(await windowController.isMinimized())) return;
        await windowController.unminimize();
        await windowController.show();
        await windowController.setFocus();
      } catch {
        console.warn("Não foi possível trazer a janela de aprovação para frente.");
      }

      if (store.getState().trust.pending?.requestId !== requestId) return;
      try {
        let granted = await notifications.isPermissionGranted();
        if (!granted) granted = (await notifications.requestPermission()) === "granted";
        if (!granted || store.getState().trust.pending?.requestId !== requestId) return;
        notifications.sendNotification({
          title: t("common.appName"),
          body: t("desktop.approval.notification"),
        });
      } catch {
        console.warn("Não foi possível exibir a notificação de novo pareamento.");
      }
    };

    void notifyIfMinimized();
  }, [notifications, pendingRequestId, store, t, windowController]);

  if (!pending) return null;

  return (
    <ApprovalDialog
      request={{ name: pending.name, model: pending.model || undefined, ip: pending.ip }}
      seconds={seconds}
      totalSeconds={pending.timeoutS}
      open
      busy={action !== null}
      hasError={errorCode !== null}
      onReject={reject}
      onApproveOnce={approveOnce}
      onApproveAlways={approveAlways}
    />
  );
}
