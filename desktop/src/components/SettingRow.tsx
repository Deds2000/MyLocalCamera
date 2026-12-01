import type { ReactNode } from "react";
import { Tooltip, TooltipContent, TooltipTrigger } from "@/components/ui/tooltip";

interface SettingRowProps {
  label: string;
  description?: string;
  disabledReason?: string;
  children: ReactNode;
}

export function SettingRow({ label, description, disabledReason, children }: SettingRowProps) {
  const control = disabledReason ? (
    <Tooltip>
      <TooltipTrigger asChild>
        <div
          role="group"
          tabIndex={0}
          aria-label={`${label}. ${disabledReason}`}
          className="rounded-sm focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
        >
          {children}
        </div>
      </TooltipTrigger>
      <TooltipContent>{disabledReason}</TooltipContent>
    </Tooltip>
  ) : children;

  return (
    <div className="flex min-h-10 items-center justify-between gap-3">
      <div className="min-w-0">
        <p className="text-sm font-medium">{label}</p>
        {description ? <p className="text-xs text-text-muted">{description}</p> : null}
      </div>
      <div className="flex max-w-[58%] shrink-0 items-center justify-end">{control}</div>
    </div>
  );
}
