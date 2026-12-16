import { useEffect, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useStore } from "zustand";
import type { StoreApi } from "zustand/vanilla";
import { FlipHorizontal2, Maximize, Mic, MicOff, Minimize, RotateCw, SwitchCamera } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Tooltip, TooltipContent, TooltipProvider, TooltipTrigger } from "@/components/ui/tooltip";
import { appStore, type AppStore } from "@/store";
import { selectAudioEnabled, toggleAudio } from "@/features/audio/audio-api";
import { rotateNext, selectMirror, toggleMirror } from "@/features/camera/presentation";

export function Toolbar({ store = appStore }: { store?: StoreApi<AppStore> }) {
  const { t } = useTranslation();
  const ui = useStore(store, (state) => state.ui);
  const mirror = useStore(store, selectMirror);
  const audioOn = useStore(store, selectAudioEnabled);
  const connected = useStore(store, (state) => state.connection.state === "connected");
  const muted = connected && !audioOn;
  const [hidden, setHidden] = useState(false);
  const timer = useRef<ReturnType<typeof window.setTimeout> | undefined>(undefined);
  const toolbarRef = useRef<HTMLDivElement>(null);
  const visible = !ui.fullscreen || !hidden;

  useEffect(() => {
    let fullscreen = store.getState().ui.fullscreen;
    return store.subscribe((state) => {
      if (state.ui.fullscreen === fullscreen) return;
      fullscreen = state.ui.fullscreen;
      setHidden(false);
    });
  }, [store]);

  useEffect(() => {
    const clearTimer = () => {
      if (timer.current !== undefined) window.clearTimeout(timer.current);
      timer.current = undefined;
    };
    const armHide = () => {
      clearTimer();
      if (!ui.fullscreen) return;
      timer.current = window.setTimeout(() => {
        timer.current = undefined;
        if (!toolbarRef.current?.contains(document.activeElement)) setHidden(true);
      }, 3000);
    };
    const show = () => {
      setHidden(false);
      armHide();
    };
    if (ui.fullscreen) {
      window.addEventListener("mousemove", show);
      armHide();
    }
    return () => {
      window.removeEventListener("mousemove", show);
      clearTimer();
    };
  }, [ui.fullscreen]);

  const buttons = [
    { key: "mirror", icon: FlipHorizontal2, label: t("desktop.toolbar.mirror"), shortcut: "M", action: () => void toggleMirror(store), pressed: mirror },
    { key: "rotate", icon: RotateCw, label: t("desktop.toolbar.rotate"), shortcut: "R", action: () => void rotateNext(store) },
    { key: "camera", icon: SwitchCamera, label: t("desktop.toolbar.switchCamera"), shortcut: "C", disabled: true, reason: t("desktop.toolbar.disabled.camera") },
    { key: "fullscreen", icon: ui.fullscreen ? Minimize : Maximize, label: ui.fullscreen ? t("desktop.toolbar.exitFullscreen") : t("desktop.toolbar.fullscreen"), shortcut: "F / F11", action: () => store.getState().setFullscreen(!ui.fullscreen) },
    { key: "mute", icon: muted ? Mic : MicOff, label: t(muted ? "desktop.toolbar.unmute" : "desktop.toolbar.mute"), shortcut: "Shift+M", action: () => void toggleAudio(store), disabled: !connected, reason: t("desktop.camera.noSession") },
  ];

  return (
    <div
      data-testid="preview-toolbar"
      ref={toolbarRef}
      role="group"
      onFocusCapture={() => {
        setHidden(false);
        if (timer.current !== undefined) window.clearTimeout(timer.current);
        timer.current = undefined;
      }}
      onBlurCapture={() => {
        if (ui.fullscreen) {
          if (timer.current !== undefined) window.clearTimeout(timer.current);
          timer.current = window.setTimeout(() => {
            timer.current = undefined;
            if (!toolbarRef.current?.contains(document.activeElement)) setHidden(true);
          }, 3000);
        }
      }}
      className={`absolute bottom-4 left-1/2 z-20 flex -translate-x-1/2 items-center gap-1 rounded-full border bg-background/95 p-1 shadow-lg motion-safe:transition-opacity ${visible ? "opacity-100" : "pointer-events-none opacity-0"}`}
      aria-label={t("desktop.toolbar.aria")}
    >
      <TooltipProvider>
        {buttons.map(({ key, icon: Icon, label, shortcut, action, disabled, reason, pressed }) => (
          <Tooltip key={key}>
            <TooltipTrigger asChild>
              {disabled ? (
                <span tabIndex={0} role="group" aria-label={`${label} — ${reason}`} className="rounded-md focus-visible:ring-2 focus-visible:ring-ring">
                  <Button
                    type="button"
                    variant="ghost"
                    size="icon"
                    className="h-9 w-9"
                    aria-label={label}
                    disabled
                  >
                    <Icon className="!size-5" aria-hidden="true" />
                  </Button>
                </span>
              ) : (
                <Button type="button" variant="ghost" size="icon" className="h-9 w-9" aria-label={label}
                  aria-pressed={key === "mirror" ? pressed : undefined} onClick={action}>
                  <Icon className="!size-5" aria-hidden="true" />
                </Button>
              )}
            </TooltipTrigger>
            <TooltipContent
              onEscapeKeyDown={(event) => {
                if (
                  event.key === "Escape" &&
                  !event.ctrlKey &&
                  !event.metaKey &&
                  !event.altKey &&
                  !event.repeat &&
                  store.getState().ui.fullscreen
                ) {
                  store.getState().setFullscreen(false);
                }
              }}
            >
              <span>{label} ({shortcut}){reason ? ` — ${reason}` : ""}</span>
            </TooltipContent>
          </Tooltip>
        ))}
      </TooltipProvider>
    </div>
  );
}
