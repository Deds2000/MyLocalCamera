import { useTranslation } from "react-i18next";
import { HealthIndicator, type HealthState } from "@/components/HealthIndicator";
import type { TauriClient } from "@/lib/tauri";
import { useVcamState } from "./useVcamState";

const STATE_COLOR: Record<string, HealthState> = {
  not_registered: "muted",
  registered: "ok",
  in_use: "accent",
  error: "danger",
};

/** Indicador da câmera virtual no rodapé (docs/ui/desktop.md §2.7). */
export function VcamIndicator({ client, intervalMs }: { client: TauriClient; intervalMs?: number }) {
  const { t } = useTranslation();
  const snap = useVcamState(client, intervalMs);
  const label = t("desktop.health.label.vcam");
  let color: HealthState = "muted";
  let detail = label;
  let isError = false;
  if (snap.status === "failed" || (snap.status === "ready" && snap.info.state === "error")) {
    const code = snap.status === "ready" ? (snap.info.errorCode ?? "unknown") : "state_unavailable";
    color = "danger";
    isError = true;
    detail = t("desktop.health.vcam.error", {
      code: t(`desktop.health.vcam.cause.${code}`, { defaultValue: code }),
    });
  } else if (snap.status === "ready") {
    const { state, consumers } = snap.info;
    color = STATE_COLOR[state] ?? "muted";
    detail =
      state === "in_use"
        ? t("desktop.health.vcam.inUse", { count: consumers })
        : state === "registered"
          ? t("desktop.health.vcam.ready")
          : t("desktop.health.vcam.notRegistered");
  }
  return (
    <div
      role="group"
      aria-live="polite"
      tabIndex={0}
      aria-label={`${label}: ${detail}`}
      data-testid="vcam-indicator"
      className="min-w-0 flex-1 rounded-md focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background"
    >
      {isError && (
        <span role="alert" className="sr-only">
          {detail}
        </span>
      )}
      <HealthIndicator kind="vcam" state={color} detail={detail} className="justify-center" />
    </div>
  );
}
