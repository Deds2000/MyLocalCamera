import { useEffect } from "react";
import { getCurrentWindow } from "@tauri-apps/api/window";
import {
  pauseActivePreview,
  reportActivePreviewError,
  resumeActivePreview,
} from "@/lib/preview-player";

/**
 * Stops the Rust preview pump while the document is hidden or the window is
 * minimized, without tying pause semantics to window focus.
 */
export function useVisibility(): void {
  useEffect(() => {
    const currentWindow =
      typeof window !== "undefined" && "__TAURI_INTERNALS__" in window
        ? getCurrentWindow()
        : null;
    let documentHidden = document.visibilityState === "hidden";
    let windowMinimized = false;
    let desiredPaused = false;
    let appliedPaused = false;
    let active = true;
    let revision = 0;
    let minimizedQuery = 0;
    let commandInFlight = false;
    let failedRevision: number | undefined;
    let unlistenResize: (() => void) | undefined;
    const drainPreviewState = async () => {
      if (commandInFlight) return;
      commandInFlight = true;
      try {
        while (active && appliedPaused !== desiredPaused) {
          const nextPaused = desiredPaused;
          const currentRevision = revision;
          try {
            await (nextPaused ? pauseActivePreview() : resumeActivePreview());
            appliedPaused = nextPaused;
            failedRevision = undefined;
          } catch {
            reportActivePreviewError();
            if (revision === currentRevision) {
              failedRevision = currentRevision;
              break;
            }
          }
        }
      } finally {
        commandInFlight = false;
        if (
          active &&
          appliedPaused !== desiredPaused &&
          failedRevision !== revision
        ) {
          void drainPreviewState();
        }
      }
    };
    const transition = () => {
      const nextPaused = documentHidden || windowMinimized;
      if (nextPaused !== desiredPaused) {
        desiredPaused = nextPaused;
        revision += 1;
        failedRevision = undefined;
      } else if (
        appliedPaused !== desiredPaused &&
        failedRevision === revision
      ) {
        // A repeated state event permits one bounded retry after a failure.
        revision += 1;
        failedRevision = undefined;
      }
      if (appliedPaused !== desiredPaused) void drainPreviewState();
    };
    const syncDocumentVisibility = () => {
      documentHidden = document.visibilityState === "hidden";
      transition();
    };
    const syncWindowMinimized = async () => {
      if (!currentWindow) return;
      const query = ++minimizedQuery;
      try {
        const nextMinimized = await currentWindow.isMinimized();
        if (!active || query !== minimizedQuery) return;
        windowMinimized = nextMinimized;
        transition();
      } catch {
        if (active && query === minimizedQuery) reportActivePreviewError();
      }
    };
    document.addEventListener("visibilitychange", syncDocumentVisibility);
    transition();
    if (currentWindow) {
      void currentWindow
        .onResized(() => {
          void syncWindowMinimized();
        })
        .then((unlisten) => {
          if (active) {
            unlistenResize = unlisten;
            // Query only after registration so a resize during setup is
            // either observed by the listener or reflected in this snapshot.
            void syncWindowMinimized();
          } else {
            unlisten();
          }
        })
        .catch(() => {
          if (active) reportActivePreviewError();
        });
    }
    return () => {
      active = false;
      minimizedQuery += 1;
      document.removeEventListener("visibilitychange", syncDocumentVisibility);
      unlistenResize?.();
    };
  }, []);
}
