import type { AppGet, AppSet } from "./types";

export type UserRotation = 0 | 90 | 180 | 270;

export interface UiSnapshot {
  activeTab: string;
  fullscreen: boolean;
  dialogs: Record<string, boolean>;
}

export interface UiSlice {
  ui: UiSnapshot;
  setActiveTab: (tab: string) => void;
  setFullscreen: (fullscreen: boolean) => void;
  setDialogOpen: (dialog: string, open: boolean) => void;
}

export function createUiSlice(set: AppSet, get: AppGet, initialTab: string): UiSlice {
  return {
    ui: { activeTab: initialTab, fullscreen: false, dialogs: {} },
    setActiveTab: (activeTab) => {
      set((state) => ({ ui: { ...state.ui, activeTab } }));
      get().setActiveTabPreference(activeTab);
    },
    setFullscreen: (fullscreen) => set((state) => ({ ui: { ...state.ui, fullscreen } })),
    setDialogOpen: (dialog, open) => set((state) => ({
      ui: { ...state.ui, dialogs: { ...state.ui.dialogs, [dialog]: open } },
    })),
  };
}
