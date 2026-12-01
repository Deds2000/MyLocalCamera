import "./lib/error-observer-bootstrap";
import React from "react";
import ReactDOM from "react-dom/client";
import { I18nextProvider } from "react-i18next";
import { createDesktopI18n } from "@localcamera/shared/i18n";
import { resolveLanguage } from "./app/lang";
import { appStore } from "./store";
import "@fontsource-variable/inter";
import "@fontsource-variable/jetbrains-mono";
import "./index.css";
import App from "./App";

type F3T10ProfilerMetadata = {
  id: string;
  phase: "mount" | "update" | "nested-update";
  actualDuration: number;
  baseDuration: number;
  startTime: number;
  commitTime: number;
};

type F3T10ProfilerWindow = Window & {
  __F3T10Profiler?: (metadata: F3T10ProfilerMetadata) => void;
};

async function bootstrap() {
  document.documentElement.classList.add("dark");
  const root = ReactDOM.createRoot(document.getElementById("root") as HTMLElement);
  if (import.meta.env.DEV && !("__TAURI_INTERNALS__" in window) &&
      new URLSearchParams(window.location.search).has("catalog")) {
    const language = resolveLanguage("system", navigator.language);
    const [{ default: Catalog }, { resources }, i18n] = await Promise.all([
      import("./app/Catalog"),
      import("./app/catalog/resources"),
      createDesktopI18n(language),
    ]);
    i18n.addResourceBundle(language, "catalogDesktop", resources[language], true, true);
    document.documentElement.lang = language;
    root.render(
      <React.StrictMode>
        <I18nextProvider i18n={i18n}><Catalog /></I18nextProvider>
      </React.StrictMode>,
    );
    return;
  }

  const i18n = await createDesktopI18n(resolveLanguage(appStore.getState().settings.language, navigator.language));
  root.render(
    <React.StrictMode>
      <I18nextProvider i18n={i18n}>
        {import.meta.env.DEV ? (
          <React.Profiler
            id="f3-t10-app"
            onRender={(id, phase, actualDuration, baseDuration, startTime, commitTime) => {
              const sink = (window as F3T10ProfilerWindow).__F3T10Profiler;
              if (typeof sink === "function") {
                try {
                  sink({ id, phase, actualDuration, baseDuration, startTime, commitTime });
                } catch {
                  // Optional instrumentation must never affect the app.
                }
              }
            }}
          >
            <App />
          </React.Profiler>
        ) : (
          <App />
        )}
      </I18nextProvider>
    </React.StrictMode>,
  );
}

void bootstrap();
