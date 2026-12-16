import { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { open as openFileDialog } from "@tauri-apps/plugin-dialog";
import { openPath } from "@tauri-apps/plugin-opener";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { FolderOpen, Pencil, LoaderCircle } from "lucide-react";
import { SettingRow } from "@/components/SettingRow";
import { Button } from "@/components/ui/button";
import { Select, SelectContent, SelectItem, SelectTrigger, SelectValue } from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import { TooltipProvider } from "@/components/ui/tooltip";
import { appStore, type AppStore } from "@/store";
import { resolveLanguage, type LanguageChoice } from "@/app/lang";
import { getActivePreviewDrawStatsInput } from "@/lib/preview-player";

type LogLevel = "error" | "warn" | "info" | "debug";

function isLogLevel(value: string): value is LogLevel {
  return value === "error" || value === "warn" || value === "info" || value === "debug";
}

export function SettingsTab({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t, i18n } = useTranslation();
  const language = useStore(store, (state) => state.settings.language);
  const effectivePort = useStore(store, (state) => state.connectionInfo?.effectivePort ?? null);
  const [logLevel, setLogLevel] = useState<LogLevel | null>(null);
  const [logLevelError, setLogLevelError] = useState(false);
  const [openingLogs, setOpeningLogs] = useState(false);
  const [openLogsError, setOpenLogsError] = useState(false);
  const [exportingDiagnostics, setExportingDiagnostics] = useState(false);
  const [exportDiagnosticsError, setExportDiagnosticsError] = useState(false);
  const [exportedDiagnosticsPath, setExportedDiagnosticsPath] = useState<string | null>(null);
  const adbPath = useStore(store, (state) => state.settings.adbPath);
  const [adbInput, setAdbInput] = useState(adbPath ?? "");
  const [adbBusy, setAdbBusy] = useState(false);
  const [adbInvalid, setAdbInvalid] = useState(false);
  const phase4 = t("desktop.settings.disabled.phase4");
  const phase9 = t("desktop.settings.disabled.phase9");

  useEffect(() => {
    const state = store.getState();
    if (!state.connectionInfo && !state.connectionInfoLoading) void state.loadConnectionInfo();
  }, [store]);

  useEffect(() => {
    let active = true;
    void invoke<string>("get_log_level").then((value) => {
      if (!active) return;
      if (isLogLevel(value)) setLogLevel(value);
      else setLogLevelError(true);
    }).catch(() => {
      if (active) setLogLevelError(true);
    });
    return () => {
      active = false;
    };
  }, []);

  const changeLanguage = (value: string) => {
    if (value !== "system" && value !== "pt-BR" && value !== "en") return;
    const next = value as LanguageChoice;
    store.getState().setLanguage(next);
    void i18n.changeLanguage(resolveLanguage(next));
  };

  const changeLogLevel = async (value: string) => {
    if (!isLogLevel(value)) return;
    setLogLevelError(false);
    try {
      await invoke<void>("set_log_level", { level: value });
      setLogLevel(value);
    } catch {
      setLogLevelError(true);
    }
  };

  const openLogs = async () => {
    setOpeningLogs(true);
    setOpenLogsError(false);
    try {
      const path = await invoke<string>("prepare_log_directory");
      await openPath(path);
    } catch {
      setOpenLogsError(true);
    } finally {
      setOpeningLogs(false);
    }
  };

  // Caminho do ADB (F5-T01): persiste no localStorage e valida no backend.
  const submitAdb = async (value: string | null) => {
    setAdbBusy(true);
    setAdbInvalid(false);
    try {
      const status = await store.getState().applyAdbPath(value);
      setAdbInvalid(status?.state === "adb_config_invalid");
    } catch {
      // Falha de IPC não é erro de caminho; mantém o texto digitado.
    } finally {
      setAdbBusy(false);
    }
  };

  const browseAdb = async () => {
    setAdbBusy(true);
    try {
      const picked = await openFileDialog({
        title: t("desktop.settings.adbPath"),
        multiple: false,
        directory: false,
        filters: [{ name: "adb", extensions: ["exe"] }],
      });
      if (picked) {
        setAdbInput(picked);
        await submitAdb(picked);
      }
    } catch {
      // Diálogo indisponível: o campo de texto continua funcionando.
    } finally {
      setAdbBusy(false);
    }
  };

  const exportDiagnostics = async () => {
    setExportingDiagnostics(true);
    setExportDiagnosticsError(false);
    setExportedDiagnosticsPath(null);
    try {
      const drawStats = await invoke("get_preview_draw_stats", {
        ...getActivePreviewDrawStatsInput(),
      });
      const { cameraState, recentRejections, bitrateHistoryKbps } = store.getState();
      // Só números e códigos: nada de nome, id, IP, token ou serial do aparelho.
      const camera = {
        rev: cameraState?.rev ?? null,
        active: cameraState?.camera.active ?? null,
        width: cameraState?.video.width ?? null,
        height: cameraState?.video.height ?? null,
        fps: cameraState?.video.fps ?? null,
        bitrateKbps: cameraState?.video.bitrateKbps ?? null,
        bitrateAuto: cameraState?.video.bitrateAuto ?? null,
        rejections: recentRejections.map(({ at, key, reason }) => ({ at, key, reason })),
        bitrateHistoryKbps,
      };
      const path = await invoke<string>("export_perf_report", { drawStats, camera });
      setExportedDiagnosticsPath(path);
    } catch {
      setExportDiagnosticsError(true);
    } finally {
      setExportingDiagnostics(false);
    }
  };

  return (
    <TooltipProvider>
    <div data-testid="settings-tab" className="space-y-5 p-4">
      <h2 className="text-base font-semibold">{t("desktop.tabs.settings")}</h2>

      <section aria-labelledby="settings-preferences-heading" className="space-y-3">
        <h3 id="settings-preferences-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.settings.language")}
        </h3>
        <SettingRow label={t("desktop.settings.language")}>
          <Select value={language} onValueChange={changeLanguage}>
            <SelectTrigger aria-label={t("desktop.settings.language")} className="w-32">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="system">{t("desktop.settings.languageSystem")}</SelectItem>
              <SelectItem value="pt-BR">{t("desktop.settings.languagePortuguese")}</SelectItem>
              <SelectItem value="en">{t("desktop.settings.languageEnglish")}</SelectItem>
            </SelectContent>
          </Select>
        </SettingRow>
        <SettingRow label={t("desktop.settings.logLevel")}>
          <Select value={logLevel ?? ""} onValueChange={(value) => void changeLogLevel(value)}>
            <SelectTrigger aria-label={t("desktop.settings.logLevel")} className="w-32" disabled={!logLevel}>
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value="error">{t("desktop.settings.logError")}</SelectItem>
              <SelectItem value="warn">{t("desktop.settings.logWarn")}</SelectItem>
              <SelectItem value="info">{t("desktop.settings.logInfo")}</SelectItem>
              <SelectItem value="debug">{t("desktop.settings.logDebug")}</SelectItem>
            </SelectContent>
          </Select>
        </SettingRow>
        {logLevelError ? (
          <p role="alert" className="text-xs text-danger">{t("desktop.settings.logLevelFailed")}</p>
        ) : null}
        <SettingRow label={t("desktop.settings.openLogs")}>
          <Button
            type="button"
            variant="outline"
            size="sm"
            aria-label={t("desktop.settings.openLogs")}
            aria-busy={openingLogs}
            disabled={openingLogs}
            onClick={() => void openLogs()}
          >
            {openingLogs
              ? <LoaderCircle className="motion-safe:animate-spin" aria-hidden="true" />
              : <FolderOpen aria-hidden="true" />}
          </Button>
        </SettingRow>
        {openLogsError ? (
          <p role="alert" className="text-xs text-danger">{t("desktop.settings.openLogsFailed")}</p>
        ) : null}
        <SettingRow label={t("desktop.settings.exportDiagnostics")}>
          <Button
            type="button"
            variant="outline"
            size="sm"
            aria-label={t("desktop.settings.exportDiagnostics")}
            aria-busy={exportingDiagnostics}
            disabled={exportingDiagnostics}
            onClick={() => void exportDiagnostics()}
          >
            {exportingDiagnostics ? <LoaderCircle className="motion-safe:animate-spin" aria-hidden="true" /> : null}
            {t("desktop.settings.exportDiagnostics")}
          </Button>
        </SettingRow>
        {exportDiagnosticsError ? (
          <p role="alert" className="text-xs text-danger">{t("desktop.settings.exportDiagnosticsFailed")}</p>
        ) : null}
        {exportedDiagnosticsPath ? (
          <p role="status" className="break-all text-xs text-text-muted">
            {t("desktop.settings.exportDiagnosticsSaved", { path: exportedDiagnosticsPath })}
          </p>
        ) : null}
      </section>

      <section aria-labelledby="settings-system-heading" className="space-y-3">
        <h3 id="settings-system-heading" className="text-xs font-semibold uppercase tracking-wide text-text-muted">
          {t("desktop.settings.about")}
        </h3>
        <SettingRow label={t("desktop.settings.startWithWindows")} disabledReason={phase4}>
          <Switch aria-label={t("desktop.settings.startWithWindows")} disabled checked={false} />
        </SettingRow>
        <SettingRow label={t("desktop.settings.trayOnClose")} disabledReason={phase4}>
          <Switch aria-label={t("desktop.settings.trayOnClose")} disabled checked={false} />
        </SettingRow>
        <SettingRow
          label={t("desktop.settings.port")}
          description={t("desktop.settings.portRestart")}
          disabledReason={phase4}
        >
          <div className="flex items-center gap-1">
            <output aria-label={t("desktop.settings.port")} className="min-w-12 text-center text-sm tabular-nums">
              {effectivePort ?? "—"}
            </output>
            <Button type="button" variant="outline" size="icon" disabled aria-label={t("desktop.settings.editPort")}>
              <Pencil aria-hidden="true" />
            </Button>
          </div>
        </SettingRow>
        <SettingRow label={t("desktop.settings.firewall")} disabledReason={phase4}>
          <Switch aria-label={t("desktop.settings.firewall")} disabled checked={false} />
        </SettingRow>
        <SettingRow label={t("desktop.settings.adbPath")}>
          <div className="flex items-center gap-1">
            <input
              aria-label={t("desktop.settings.adbPath")}
              data-testid="adb-path-input"
              value={adbInput}
              disabled={adbBusy}
              placeholder="adb.exe"
              onChange={(event) => setAdbInput(event.target.value)}
              onKeyDown={(event) => {
                if (event.key === "Enter") void submitAdb(adbInput.trim() || null);
              }}
              onBlur={() => {
                if ((adbInput.trim() || null) !== adbPath) void submitAdb(adbInput.trim() || null);
              }}
              className="h-9 w-56 rounded-md border border-input bg-transparent px-2 text-xs"
            />
            <Button
              type="button"
              variant="outline"
              size="sm"
              disabled={adbBusy}
              aria-label={t("desktop.settings.browse")}
              onClick={() => void browseAdb()}
            >
              {t("desktop.settings.browse")}
            </Button>
            <Button
              type="button"
              variant="outline"
              size="sm"
              disabled={adbBusy}
              aria-label={t("desktop.settings.adbPathClear")}
              onClick={() => {
                setAdbInput("");
                void submitAdb(null);
              }}
            >
              {t("desktop.settings.adbPathClear")}
            </Button>
          </div>
        </SettingRow>
        {adbInvalid ? (
          <p role="alert" className="text-xs text-danger">{t("desktop.settings.adbPathInvalid")}</p>
        ) : null}
        <SettingRow label={t("desktop.settings.vcam")} disabledReason={phase9}>
          <Switch aria-label={t("desktop.settings.vcam")} disabled checked={false} />
        </SettingRow>
        <p className="border-t border-glass-border pt-3 text-xs text-text-muted">
          {t("desktop.settings.about")} · {t("desktop.titlebar.logoLocal")}{t("desktop.titlebar.logoCamera")}
        </p>
      </section>
    </div>
    </TooltipProvider>
  );
}
