import { useEffect, useState } from "react";
import { useStore } from "zustand";
import Titlebar from "./Titlebar";
import { panelWidth } from "./layout";
import { SidePanel } from "@/components/SidePanel";
import { PreviewArea } from "@/features/preview/PreviewArea";
import { VcamSetupAssistant } from "@/features/vcam/VcamSetupAssistant";
import { HealthBar } from "@/features/health/HealthBar";
import { useVisibility } from "@/hooks/useVisibility";
import { tauri } from "@/lib/tauri";
import { appStore } from "@/store";

/** Grade do app (F3-T01): titlebar 40 px · (preview + painel) · rodapé 32 px. */

function useWindowWidth(): number {
  const [width, setWidth] = useState<number>(() =>
    typeof window === "undefined" ? 1280 : window.innerWidth,
  );
  useEffect(() => {
    const onResize = () => setWidth(window.innerWidth);
    window.addEventListener("resize", onResize);
    return () => window.removeEventListener("resize", onResize);
  }, []);
  return width;
}

export default function Shell() {
  useVisibility();
  const width = useWindowWidth();
  const fullscreen = useStore(appStore, (state) => state.ui.fullscreen);

  return (
    <div className={`flex h-full flex-col ${fullscreen ? "bg-black" : "bg-bg text-text"}`}>
      {!fullscreen ? <Titlebar /> : null}
      <div className="flex min-h-0 flex-1">
        <PreviewArea width={width} />
        {!fullscreen ? (
          <aside
            data-testid="panel"
            data-panel-width={panelWidth(width)}
            className="h-full min-w-0 shrink-0 overflow-hidden border-l border-glass-border bg-raised"
            style={{ width: panelWidth(width) }}
          >
            <SidePanel width={width} />
          </aside>
        ) : null}
      </div>
      {!fullscreen ? <VcamSetupAssistant client={tauri} /> : null}
      {!fullscreen ? (
        <footer
          data-testid="footer"
          className="h-8 shrink-0 border-t border-glass-border bg-raised"
        >
          <HealthBar />
        </footer>
      ) : null}
    </div>
  );
}
