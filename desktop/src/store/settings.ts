import type { LanguageChoice } from "@/app/lang";
import type { AppSet } from "./types";

const LANGUAGE_KEY = "lang";
const ACTIVE_TAB_KEY = "active-tab";
const NETWORK_INTERFACE_KEY = "network-interface";
const ADB_PATH_KEY = "adb-path";
const USB_AUTO_CONNECT_KEY = "usb-auto-connect";

export interface SettingsSnapshot {
  language: LanguageChoice;
  activeTab: string;
  networkInterface: string | null;
  /** Caminho do adb escolhido pelo usuário (F5-T01); `null` = sem config. */
  adbPath: string | null;
  /** "Conectar automaticamente ao plugar" (F5-T11); padrão desligado. */
  usbAutoConnect: boolean;
}

export interface SettingsSlice {
  settings: SettingsSnapshot;
  setLanguage: (language: LanguageChoice) => void;
  setActiveTabPreference: (activeTab: string) => void;
  setNetworkInterface: (networkInterface: string | null) => void;
  setAdbPathPreference: (adbPath: string | null) => void;
  setUsbAutoConnectPreference: (enabled: boolean) => void;
}

function readPreference(key: string): string | null {
  try {
    return localStorage.getItem(key);
  } catch {
    // Storage can be unavailable; keep the in-memory default.
  }
  return null;
}

function persistPreference(key: string, value: string | null): void {
  try {
    if (value === null) localStorage.removeItem(key);
    else localStorage.setItem(key, value);
  } catch {
    // Keep the in-memory preference if persistent storage is unavailable.
  }
}

function readPathPreference(key: string): string | null {
  const saved = readPreference(key);
  return saved !== null && saved.trim() !== "" ? saved : null;
}

export function createSettingsSlice(set: AppSet): SettingsSlice {
  const savedLanguage = readPreference(LANGUAGE_KEY);
  const language: LanguageChoice = savedLanguage === "pt-BR" || savedLanguage === "en"
    ? savedLanguage
    : "system";
  return {
    settings: {
      language,
      activeTab: readPreference(ACTIVE_TAB_KEY) ?? "connection",
      networkInterface: readPreference(NETWORK_INTERFACE_KEY),
      adbPath: readPathPreference(ADB_PATH_KEY),
      usbAutoConnect: readPreference(USB_AUTO_CONNECT_KEY) === "true",
    },
    setLanguage: (language) => {
      set((state) => ({ settings: { ...state.settings, language } }));
      persistPreference(LANGUAGE_KEY, language);
    },
    setActiveTabPreference: (activeTab) => {
      set((state) => ({ settings: { ...state.settings, activeTab } }));
      persistPreference(ACTIVE_TAB_KEY, activeTab);
    },
    setNetworkInterface: (networkInterface) => {
      set((state) => ({ settings: { ...state.settings, networkInterface } }));
      persistPreference(NETWORK_INTERFACE_KEY, networkInterface);
    },
    setAdbPathPreference: (adbPath) => {
      set((state) => ({ settings: { ...state.settings, adbPath } }));
      persistPreference(ADB_PATH_KEY, adbPath);
    },
    setUsbAutoConnectPreference: (enabled) => {
      set((state) => ({ settings: { ...state.settings, usbAutoConnect: enabled } }));
      persistPreference(USB_AUTO_CONNECT_KEY, enabled ? "true" : "false");
    },
  };
}
