import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@/components/ui/button";
import { ScrollArea } from "@/components/ui/scroll-area";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { Toaster } from "@/components/ui/sonner";
import { toast } from "sonner";

export function CatalogControls() {
  const { t } = useTranslation("catalogDesktop");
  const [tab, setTab] = useState("camera");
  const [camera, setCamera] = useState("back");
  const [enabled, setEnabled] = useState(true);
  const [rotation, setRotation] = useState("0");

  return (
    <section aria-labelledby="catalog-wrapper-controls-heading" className="border-t border-glass-border py-5">
      <h2 id="catalog-wrapper-controls-heading" className="mb-3 text-base font-semibold">{t("controls")}</h2>
      <Tabs value={tab} onValueChange={setTab} className="space-y-3">
        <TabsList aria-label={t("controls")} className="h-10 gap-1">
          <TabsTrigger value="camera" className="min-h-8 min-w-28 focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2">{t("cameraBack")}</TabsTrigger>
          <TabsTrigger value="settings" className="min-h-8 min-w-28 focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2">{t("setting")}</TabsTrigger>
        </TabsList>
        <TabsContent value="camera" className="mt-0 rounded-md border border-glass-border p-3">
          <div className="flex flex-wrap items-center gap-4">
            <label htmlFor="catalog-control-camera" className="text-sm font-medium">{t("controls")}</label>
            <Select value={camera} onValueChange={setCamera}>
              <SelectTrigger id="catalog-control-camera" className="min-h-8 w-48 focus-visible:ring-2 focus-visible:ring-ring">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="back">{t("cameraBack")}</SelectItem>
                <SelectItem value="front">{t("cameraFront")}</SelectItem>
              </SelectContent>
            </Select>
            <Button variant="outline" className="min-h-8" disabled>{t("disabled")}</Button>
            <TooltipProvider>
              <Tooltip>
                <TooltipTrigger asChild>
                  <Button variant="ghost" className="min-h-8 focus-visible:ring-2 focus-visible:ring-ring">{t("tooltip")}</Button>
                </TooltipTrigger>
                <TooltipContent>{t("description")}</TooltipContent>
              </Tooltip>
            </TooltipProvider>
          </div>
        </TabsContent>
        <TabsContent value="settings" className="mt-0 rounded-md border border-glass-border p-3">
          <div className="flex min-h-8 items-center gap-3">
            <Switch id="catalog-control-enabled" className="h-7 w-12 [&>span]:h-6 [&>span]:w-6 data-[state=checked]:[&>span]:translate-x-5 data-[state=unchecked]:[&>span]:translate-x-0" checked={enabled} onCheckedChange={setEnabled} />
            <label htmlFor="catalog-control-enabled" className="text-sm">{t("setting")}</label>
            <Switch id="catalog-control-disabled" disabled aria-label={t("disabled")} />
            <span className="text-sm text-text-muted">{t("disabled")}</span>
          </div>
          <div className="mt-3 flex flex-wrap items-center gap-3">
            <ToggleGroup
              data-testid="catalog-toggle-group"
              type="single"
              value={rotation}
              onValueChange={(value) => value && setRotation(value)}
              aria-label={t("rotation")}
              className="gap-0 rounded-md border border-input"
            >
              {["0", "90", "180", "270"].map((angle) => (
                <ToggleGroupItem
                  key={angle}
                  value={angle}
                  disabled={angle === "270"}
                  aria-label={t("rotationAngle", { angle })}
                  className="min-h-8 min-w-8 rounded-none px-1.5 first:rounded-l-md last:rounded-r-md"
                >
                  {angle}°
                </ToggleGroupItem>
              ))}
            </ToggleGroup>
             <Button data-testid="catalog-toast-success" variant="outline" className="min-h-8" onClick={() => toast.success(t("toastSuccess"))}>{t("toastSuccessButton")}</Button>
             <Button data-testid="catalog-toast-error" variant="outline" className="min-h-8" onClick={() => toast.error(t("toastError"))}>{t("toastErrorButton")}</Button>
          </div>
        </TabsContent>
      </Tabs>
      <Toaster duration={4000} toastOptions={{ classNames: { toast: "motion-reduce:!transition-none motion-reduce:!animate-none" } }} />
      <ScrollArea aria-label={t("description")} className="mt-3 h-16 max-w-md rounded-md border border-glass-border p-2">
        <p className="text-sm text-text-muted">{t("description")} {t("description")}</p>
      </ScrollArea>
    </section>
  );
}
