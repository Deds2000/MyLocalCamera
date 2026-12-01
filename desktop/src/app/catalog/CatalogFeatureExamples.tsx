import { useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { createTauriClient, createMockTauriAdapter, type TrustedDevice } from "@/lib/tauri";
import { createAppStore } from "@/store";
import { TrustedList } from "@/features/connection/TrustedList";
import { EmptyState } from "@/features/preview/EmptyState";
import { AudioTab } from "@/features/audio/AudioTab";
import { PreviewFrame } from "@/components/PreviewFrame";
import { ApprovalDialog } from "@/components/ApprovalDialog";
import { Button } from "@/components/ui/button";

const EXAMPLE_DEVICE: TrustedDevice = {
  deviceId: "catalog-device",
  name: "LocalCamera demo",
  model: "Android demo",
  // Stable 90-day-old timestamp avoids a relative-time snapshot changing per render.
  lastSeen: Math.floor(Date.now() / 1000) - 90 * 24 * 60 * 60,
  lastIp: "192.0.2.10",
};
const trustedScenarios = ["normal", "loading", "empty", "error"] as const;
type TrustedScenario = (typeof trustedScenarios)[number];

function createCatalogStore(scenario: TrustedScenario) {
  const adapter = createMockTauriAdapter();
  let trusted = scenario === "normal" ? [EXAMPLE_DEVICE] : [];
  adapter.invoke = async <T,>(command: string): Promise<T> => {
    if (command === "list_trusted") {
      if (scenario === "loading") return new Promise<T>(() => {});
      if (scenario === "error") throw new Error("Catalog trusted-list failure");
      return trusted as T;
    }
    if (command === "revoke_trusted") {
      trusted = [];
      return true as T;
    }
    throw new Error("Unsupported catalog-only mock command");
  };
  return createAppStore(createTauriClient(adapter));
}

export function CatalogFeatureExamples() {
  const { t } = useTranslation("catalogDesktop");
  const [scenario, setScenario] = useState<TrustedScenario>("normal");
  const store = useMemo(() => createCatalogStore(scenario), [scenario]);
  const [approval, setApproval] = useState<"closed" | "normal" | "error" | "busy">("closed");
  const [overlay, setOverlay] = useState(false);

  return (
    <div className="space-y-6">
      <section aria-labelledby="catalog-trusted" data-testid="catalog-trusted-examples">
        <h2 id="catalog-trusted" className="mb-3 text-base font-semibold">{t("device")}</h2>
        <div className="mb-3 flex flex-wrap gap-2">
          {trustedScenarios.map((item) => (
            <Button
              key={item}
              type="button"
              variant={scenario === item ? "secondary" : "outline"}
              aria-pressed={scenario === item}
              data-testid={`catalog-trusted-${item}`}
              onClick={() => setScenario(item)}
            >
              {t(item)}
            </Button>
          ))}
        </div>
        <TrustedList key={scenario} store={store} />
      </section>
      <section aria-labelledby="catalog-real-empty">
        <h2 id="catalog-real-empty" className="mb-3 text-base font-semibold">{t("empty")}</h2>
        <div className="min-h-64 rounded-lg border border-glass-border bg-raised p-4"><EmptyState /></div>
      </section>
      <section aria-labelledby="catalog-audio">
        <h2 id="catalog-audio" className="mb-3 text-base font-semibold">{t("level")}</h2>
        <AudioTab />
      </section>
      <section aria-labelledby="catalog-real-preview">
        <h2 id="catalog-real-preview" className="mb-3 text-base font-semibold">{t("preview")}</h2>
        <div className="max-w-3xl" data-testid="catalog-preview-frame">
          <PreviewFrame overlay={overlay ? <p className="text-sm text-white">{t("previewOverlay")}</p> : undefined}>
            <div className="flex h-full items-center justify-center p-6 text-center text-sm text-text-muted">{t("previewMessage")}</div>
          </PreviewFrame>
          <Button
            type="button"
            className="mt-2 min-h-11"
            variant="outline"
            data-testid="catalog-preview-overlay"
            aria-pressed={overlay}
            onClick={() => setOverlay((value) => !value)}
          >
            {t("previewOverlay")}
          </Button>
        </div>
      </section>
      <section aria-labelledby="catalog-real-approval">
        <h2 id="catalog-real-approval" className="mb-3 text-base font-semibold">{t("approval")}</h2>
        <div className="flex flex-wrap gap-2">
          {(["normal", "error", "busy"] as const).map((mode) => (
            <Button
              key={mode}
              type="button"
              className="min-h-11"
              variant="outline"
              data-testid={`catalog-approval-${mode}`}
              onClick={() => setApproval(mode)}
            >
              {t(mode)}
            </Button>
          ))}
        </div>
        <ApprovalDialog
          request={{ name: t("deviceName"), model: t("deviceModel"), ip: "192.0.2.10" }}
          seconds={18}
          open={approval !== "closed"}
          busy={approval === "busy"}
          hasError={approval === "error"}
          onOpenChange={(open) => { if (!open) setApproval("closed"); }}
          onReject={() => setApproval("closed")}
          onApproveOnce={() => setApproval("closed")}
          onApproveAlways={() => setApproval("closed")}
        />
      </section>
    </div>
  );
}
