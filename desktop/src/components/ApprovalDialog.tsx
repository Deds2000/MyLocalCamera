import { Shield } from "lucide-react";
import { useRef } from "react";
import { useTranslation } from "react-i18next";

import {
  AlertDialog,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogTitle,
} from "./ui/alert-dialog";
import { Button } from "./ui/button";

export interface ApprovalRequest {
  name: string;
  model?: string;
  ip: string;
}

export interface ApprovalDialogProps {
  request: ApprovalRequest;
  /** Contagem regressiva a exibir (segundos; autoridade do timeout é o servidor). */
  seconds: number;
  onReject: () => void;
  onApproveOnce: () => void;
  onApproveAlways: () => void;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  totalSeconds?: number;
  busy?: boolean;
  hasError?: boolean;
}

/**
 * Esqueleto apresentacional da aprovação de dispositivo (ui-spec §2.8.1):
 * escudo, título com nome, modelo/IP, 3 botões e contagem de 30 s.
 * O comportamento (foco em Recusar, Esc/clique fora = recusar, notificação
 * Windows, autoridade do timeout) é implementado na F3-T05.
 */
export function ApprovalDialog({
  request,
  seconds,
  onReject,
  onApproveOnce,
  onApproveAlways,
  open = true,
  onOpenChange,
  totalSeconds = 30,
  busy = false,
  hasError = false,
}: ApprovalDialogProps) {
  const { t } = useTranslation();
  const rejectButtonRef = useRef<HTMLButtonElement>(null);
  const remaining = Math.max(0, seconds);
  const progress = totalSeconds > 0 ? remaining / totalSeconds : 0;
  const circumference = 2 * Math.PI * 15;

  return (
    <AlertDialog
      open={open}
      onOpenChange={(nextOpen) => {
        if (!nextOpen) onReject();
        onOpenChange?.(nextOpen);
      }}
    >
      <AlertDialogContent
        data-testid="approval-dialog"
        aria-busy={busy}
        className="w-full max-w-md gap-4"
        onOpenAutoFocus={(event) => {
          event.preventDefault();
          rejectButtonRef.current?.focus();
        }}
        onEscapeKeyDown={(event) => {
          event.preventDefault();
          onReject();
        }}
        onOutsidePointerDown={(event) => {
          event.preventDefault();
          onReject();
        }}
      >
        <div className="flex items-center gap-3">
          <Shield
            data-testid="approval-shield"
            aria-hidden="true"
            className="h-8 w-8 shrink-0 text-brand"
          />
          <AlertDialogTitle data-testid="approval-title">
            {t("desktop.approval.title", { name: request.name })}
          </AlertDialogTitle>
        </div>
        <AlertDialogDescription data-testid="approval-body">
          {t("desktop.approval.body", { model: request.model ?? "", ip: request.ip })}
        </AlertDialogDescription>
        <div className="flex items-center gap-2 text-xs text-text-muted">
          <svg data-testid="approval-countdown-ring" aria-hidden="true" className="size-8 -rotate-90" viewBox="0 0 36 36">
            <circle cx="18" cy="18" r="15" fill="none" stroke="currentColor" strokeOpacity="0.2" strokeWidth="3" />
            <circle
              cx="18"
              cy="18"
              r="15"
              fill="none"
              stroke="currentColor"
              strokeWidth="3"
              strokeDasharray={circumference}
              strokeDashoffset={circumference * (1 - progress)}
              strokeLinecap="round"
            />
          </svg>
          <p data-testid="approval-timer" role="timer" aria-live="off">
            {t("desktop.approval.timer", { seconds: remaining })}
          </p>
        </div>
        {hasError && <p role="alert" className="text-sm text-danger">{t("common.errors.generic")}</p>}
        <div className="flex flex-col-reverse gap-2 sm:flex-row sm:justify-end">
          <Button ref={rejectButtonRef} variant="ghost" onClick={onReject} disabled={busy} data-testid="approval-reject">
            {t("desktop.approval.reject")}
          </Button>
          <Button variant="secondary" onClick={onApproveOnce} disabled={busy} data-testid="approval-once">
            {t("desktop.approval.once")}
          </Button>
          <Button
            variant="default"
            onClick={onApproveAlways}
            disabled={busy}
            data-testid="approval-always"
            className="bg-gradient-to-r from-brand-strong to-brand text-bg hover:opacity-90"
          >
            {t("desktop.approval.always")}
          </Button>
        </div>
      </AlertDialogContent>
    </AlertDialog>
  );
}
