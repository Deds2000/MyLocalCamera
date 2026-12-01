import { useState } from "react";
import type { ReactNode } from "react";
import { useTranslation } from "react-i18next";
import { StatusChip, StatTile, SegmentedControl } from "@localcamera/shared/ui";
import type { ConnectionState } from "@localcamera/shared/ui";
import { HealthIndicator } from "@/components/HealthIndicator";
import { QRCard } from "@/components/QRCard";
import { SettingRow } from "@/components/SettingRow";
import { Button } from "@/components/ui/button";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { CatalogControls } from "./catalog/CatalogControls";
import { CatalogFeatureExamples } from "./catalog/CatalogFeatureExamples";

const states: ConnectionState[] = ["idle", "connecting", "pending", "streaming", "reconnecting", "error"];

function Section({ id, title, children }: { id: string; title: string; children: ReactNode }) {
  return <section aria-labelledby={id} className="border-t border-glass-border py-5">
    <h2 id={id} className="mb-3 text-base font-semibold">{title}</h2>{children}
  </section>;
}

export default function Catalog() {
  const { t } = useTranslation(["catalogDesktop", "translation"]);
  const [camera, setCamera] = useState("back");
  return <TooltipProvider><main data-testid="catalog-desktop" className="mx-auto max-w-6xl px-6 py-8 text-text">
    <header className="mb-5"><h1 className="text-2xl font-semibold">{t("title")}</h1><p className="mt-1 text-sm text-text-muted">{t("subtitle")}</p></header>
    <Section id="catalog-status" title={t("status")}>
      <div className="flex flex-wrap gap-2">
        {states.map((state) => (
          <span data-testid={`catalog-status-${state}`} key={state}>
            <StatusChip state={state} label={t(`common.state.${state}`, { ns: "translation" })} />
          </span>
        ))}
      </div>
    </Section>
    <Section id="catalog-stats" title={t("stats")}>
      <div className="grid grid-cols-1 gap-3 sm:grid-cols-3" data-testid="catalog-stats-normal">
        <StatTile label={t("fps")} value={30} unit="fps" />
        <StatTile label={t("latency")} value={24} unit="ms" />
        <StatTile label={t("dropped")} value={0} />
      </div>
      <div className="mt-3 grid gap-3 sm:grid-cols-2">
        <div data-testid="catalog-long-pt-br" lang="pt-BR">
          <StatTile className="min-w-0 break-words" label={t("long")} value={t("longCopy")} />
        </div>
        <div data-testid="catalog-pseudo" lang="pt-BR">
          <StatTile className="min-w-0 break-words" label={t("pseudo")} value={t("pseudoCopy")} />
        </div>
      </div>
    </Section>
    <Section id="catalog-controls" title={t("controls")}>
      <div className="max-w-md" data-testid="catalog-segmented"><SegmentedControl ariaLabel={t("controls")} value={camera} onChange={setCamera} options={[
        { value: "back", label: t("cameraBack") }, { value: "front", label: t("cameraFront") }, { value: "off", label: t("unavailable"), disabled: true, disabledReason: t("description") },
      ]} /></div>
    </Section>
    <Section id="catalog-setting" title={t("setting")}>
      <SettingRow label={t("setting")} description={t("description")}>
        <Button variant="outline" className="min-h-7" disabled>{t("disabled")}</Button>
      </SettingRow>
      <div data-testid="catalog-disabled" className="mt-2"><SettingRow label={t("disabled")} disabledReason={t("description")}><Button variant="outline" className="min-h-7" disabled>{t("disabled")}</Button></SettingRow></div>
    </Section>
    <CatalogFeatureExamples />
    <CatalogControls />
    <Section id="catalog-health" title={t("health")}>
      <div className="flex flex-wrap gap-3">{(["ok", "warn", "danger", "muted", "accent"] as const).map((state) =>
        <span data-testid={`catalog-health-${state}`} key={state}>
          <HealthIndicator kind={state} state={state} detail={t(`healthStates.${state}`)} />
        </span>)}</div>
    </Section>
    <Section id="catalog-qr" title={t("qr")}>
      <div data-testid="catalog-qr">
        <QRCard uri="localcamera://demo-only" label={t("qr")} hosts={["192.0.2.10"]} port={48651} size={120} />
      </div>
    </Section>
    <Section id="catalog-tooltip" title={t("tooltip")}>
      <Tooltip>
        <TooltipTrigger asChild><Button variant="outline" className="min-h-7">{t("tooltip")}</Button></TooltipTrigger>
        <TooltipContent>{t("description")}</TooltipContent>
      </Tooltip>
    </Section>
  </main></TooltipProvider>;
}
