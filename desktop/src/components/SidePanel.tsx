import { useEffect } from "react";
import { AnimatePresence, motion } from "framer-motion";
import { Camera, MicOff, Settings, Wifi } from "lucide-react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { AudioTab } from "@/features/audio/AudioTab";
import { CameraTab } from "@/features/camera/CameraTab";
import { ConnectionTab } from "@/features/connection/ConnectionTab";
import { SettingsTab } from "@/features/settings/SettingsTab";
import { useReducedMotion } from "@/hooks/useReducedMotion";
import { sectionVariants } from "@/lib/motion";
import { appStore, type AppStore } from "@/store";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";

const tabs = [
  { value: "connection", label: "desktop.tabs.connection", Icon: Wifi },
  { value: "camera", label: "desktop.tabs.camera", Icon: Camera },
  { value: "audio", label: "desktop.tabs.audio", Icon: MicOff },
  { value: "settings", label: "desktop.tabs.settings", Icon: Settings },
] as const;

type TabValue = (typeof tabs)[number]["value"];

function isTabValue(value: string): value is TabValue {
  return tabs.some((tab) => tab.value === value);
}

export function SidePanel({
  width,
  store = appStore,
}: {
  width: number;
  store?: StoreApi<AppStore>;
}) {
  const { t } = useTranslation();
  const savedTab = useStore(store, (state) => state.ui.activeTab);
  const activeTab: TabValue = isTabValue(savedTab) ? savedTab : "connection";
  const compact = width < 1100;
  const reducedMotion = useReducedMotion();

  useEffect(() => {
    if (!isTabValue(savedTab)) store.getState().setActiveTab("connection");
  }, [savedTab, store]);

  const content =
    activeTab === "connection" ? (
      <ConnectionTab store={store} />
    ) : activeTab === "camera" ? (
      <CameraTab store={store} />
    ) : activeTab === "audio" ? (
      <AudioTab store={store} />
    ) : (
      <SettingsTab store={store} />
    );

  return (
    <TooltipProvider>
      <div
        data-testid="side-panel"
        data-compact={compact}
        className="flex h-full min-h-0 flex-col pt-4"
      >
        <Tabs
          className="flex min-h-0 flex-1 flex-col"
          value={activeTab}
          onValueChange={(value) => {
            if (isTabValue(value)) store.getState().setActiveTab(value);
          }}
        >
          <TabsList
            aria-label={t("desktop.tabs.panel")}
            data-testid="side-panel-tabs"
            className={`mx-4 grid h-10 shrink-0 ${compact ? "grid-cols-4" : "grid-cols-[repeat(4,minmax(max-content,1fr))]"}`}
          >
            {tabs.map(({ value, label, Icon }) => {
              const title = t(label);
              const trigger = (
                <TabsTrigger
                  key={value}
                  value={value}
                  aria-label={title}
                  data-testid={`tab-${value}`}
                  className={`h-8 min-w-0 gap-1 text-xs ${compact ? "px-1.5" : "px-1"}`}
                >
                  <Icon className="size-4 shrink-0" aria-hidden="true" />
                  {compact ? null : <span className="whitespace-nowrap">{title}</span>}
                </TabsTrigger>
              );
              return compact ? (
                <Tooltip key={value}>
                  <TooltipTrigger asChild>{trigger}</TooltipTrigger>
                  <TooltipContent>{title}</TooltipContent>
                </Tooltip>
              ) : (
                trigger
              );
            })}
          </TabsList>
          <TabsContent
            value={activeTab}
            data-testid="active-tab-content"
            className="m-0 min-h-0 flex-1 overflow-hidden focus-visible:ring-0"
          >
            <div
              data-testid="side-panel-scroll"
              className="h-full overflow-y-auto overflow-x-hidden"
            >
              <AnimatePresence mode="wait" initial={false}>
                <motion.div
                  key={activeTab}
                  variants={sectionVariants(reducedMotion)}
                  initial="initial"
                  animate="animate"
                  exit="exit"
                  className="min-h-full"
                >
                  {content}
                </motion.div>
              </AnimatePresence>
            </div>
          </TabsContent>
        </Tabs>
      </div>
    </TooltipProvider>
  );
}
