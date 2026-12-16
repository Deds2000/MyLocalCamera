import { useEffect } from "react";
import { appStore, type AppStore } from "@/store";
import type { StoreApi } from "zustand";
import { toggleAudio } from "@/features/audio/audio-api";
import { rotateNext, toggleMirror } from "@/features/camera/presentation";

function isEditableTarget(target: EventTarget | null): boolean {
  const element = target instanceof Element ? target : document.activeElement;
  return element instanceof Element && Boolean(element.closest(
    "input, textarea, select, [contenteditable]",
  ));
}

export function useShortcuts(store: StoreApi<AppStore> = appStore): void {
  useEffect(() => {
    function onKeyDown(event: KeyboardEvent) {
      if (event.defaultPrevented || event.repeat || event.altKey) return;

      if (event.ctrlKey && !event.metaKey && !event.shiftKey && !isEditableTarget(event.target)) {
        const tabs: Record<string, string> = {
          "1": "connection",
          "2": "camera",
          "3": "audio",
          "4": "settings",
          ",": "settings",
        };
        const tab = tabs[event.key];
        if (tab) {
          event.preventDefault();
          store.getState().setActiveTab(tab);
          return;
        }
      }
      if (event.ctrlKey || event.metaKey) return;

      const key = event.key.toLowerCase();
      if (key === "escape") {
        if (!store.getState().ui.fullscreen) return;
        event.preventDefault();
        store.getState().setFullscreen(false);
        return;
      }

      if (key === "m" && event.shiftKey && !isEditableTarget(event.target)) {
        if (store.getState().connection.state !== "connected") return;
        event.preventDefault();
        void toggleAudio(store);
        return;
      }
      if (event.shiftKey || isEditableTarget(event.target)) return;

      const state = store.getState();
      // Espelho e rotação viram SET: sem sessão ativa não há para quem enviar.
      if ((key === "m" || key === "r") && state.connection.state !== "connected") return;
      if (key === "m") {
        event.preventDefault();
        void toggleMirror(store);
      } else if (key === "r") {
        event.preventDefault();
        void rotateNext(store);
      } else if (key === "f" || key === "f11") {
        event.preventDefault();
        state.setFullscreen(!state.ui.fullscreen);
      }
    }

    window.addEventListener("keydown", onKeyDown);
    return () => window.removeEventListener("keydown", onKeyDown);
  }, [store]);
}
