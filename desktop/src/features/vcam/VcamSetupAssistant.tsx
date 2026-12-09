import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@/components/ui/button";
import type { TauriClient, VcamFixResult } from "@/lib/tauri";
import { useVcamState } from "./useVcamState";

const DISMISS_KEY = "localcamera.vcam.setupDismissed";

function readDismissed(): boolean {
  try {
    return sessionStorage.getItem(DISMISS_KEY) === "1";
  } catch {
    return false;
  }
}

const VERIFY_MS = 10_000;

type Phase =
  | { kind: "idle" }
  | { kind: "running" }
  | { kind: "undetected" }
  | { kind: "done"; result: VcamFixResult };

/**
 * Assistente de primeiro uso (F4-T07): só no estado real `not_registered`.
 * Nunca repete o UAC sozinho: cada tentativa exige um clique em Corrigir/Tentar novamente.
 */
export function VcamSetupAssistant({ client, intervalMs, verifyMs = VERIFY_MS }: { client: TauriClient; intervalMs?: number; verifyMs?: number }) {
  const { t } = useTranslation();
  const snap = useVcamState(client, intervalMs);
  const [dismissed, setDismissed] = useState(readDismissed);
  const [phase, setPhase] = useState<Phase>({ kind: "idle" });

  const shown = snap.status === "ready" && snap.info.state === "not_registered" && !dismissed;
  const wasShown = useRef(false);
  const okDone = phase.kind === "done" && phase.result.code === "ok";

  // Depois de `ok`, o registro precisa aparecer no estado real em `verifyMs`; senão volta a tentar.
  useEffect(() => {
    if (!okDone) return;
    const id = setTimeout(() => setPhase({ kind: "undetected" }), verifyMs);
    return () => clearTimeout(id);
  }, [okDone, verifyMs]);

  // Sucesso real (sumiu sem dispensa): devolve o foco ao indicador da câmera.
  useEffect(() => {
    if (wasShown.current && !shown && !dismissed) {
      document.querySelector<HTMLElement>('[data-testid="vcam-indicator"]')?.focus();
    }
    wasShown.current = shown;
  }, [shown, dismissed]);

  if (snap.status !== "ready" || snap.info.state !== "not_registered" || dismissed) return null;

  const fix = () => {
    setPhase({ kind: "running" });
    client.fixVcam().then(
      (result) => setPhase({ kind: "done", result }),
      () => setPhase({ kind: "done", result: { code: "failed" } }),
    );
  };
  const dismiss = () => {
    try {
      sessionStorage.setItem(DISMISS_KEY, "1");
    } catch {
      /* só memória */
    }
    setDismissed(true);
  };

  const result = phase.kind === "done" ? phase.result : null;
  let status: string | null = null;
  let isError = false;
  if (phase.kind === "running") status = t("desktop.vcam.setup.running");
  else if (phase.kind === "undetected") {
    isError = true;
    status = t("desktop.vcam.setup.notDetected");
  } else if (result?.code === "ok") status = t("desktop.vcam.setup.verifying");
  else if (result?.code === "cancelled") status = t("desktop.vcam.setup.cancelled");
  else if (result) {
    isError = true;
    const cause = t(`desktop.vcam.setup.cause.${result.code}`, { defaultValue: result.code });
    status =
      result.exitCode != null
        ? t("desktop.vcam.setup.failedExit", { cause, exit: result.exitCode })
        : t("desktop.vcam.setup.failed", { cause });
  }
  const busy = phase.kind === "running" || result?.code === "ok";
  const retry = phase.kind === "undetected" || (result != null && result.code !== "ok");

  return (
    <section
      role="region"
      aria-labelledby="vcam-setup-title"
      data-testid="vcam-setup"
      className="flex shrink-0 flex-wrap items-center gap-3 border-t border-glass-border bg-raised px-4 py-2 text-sm"
    >
      <div className="min-w-0 flex-1">
        <p id="vcam-setup-title" className="font-medium">
          {t("desktop.vcam.setup.title")}
        </p>
        <p className="text-muted-foreground">{t("desktop.vcam.setup.body")}</p>
        {status && (
          <p role={isError ? "alert" : "status"} className={isError ? "text-destructive" : undefined}>
            {status}
          </p>
        )}
      </div>
      <Button size="sm" onClick={fix} disabled={busy}>
        {t(retry ? "desktop.vcam.setup.retry" : "desktop.vcam.setup.fix")}
      </Button>
      <Button size="sm" variant="ghost" onClick={dismiss} disabled={phase.kind === "running"}>
        {t("desktop.vcam.setup.later")}
      </Button>
    </section>
  );
}
