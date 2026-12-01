import "./lib/error-observer-bootstrap";
import React from "react";
import ReactDOM from "react-dom/client";
import { I18nextProvider } from "react-i18next";
import { createI18n } from "@localcamera/shared/i18n";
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
  const i18n = await createI18n(resolveLanguage(appStore.getState().settings.language, navigator.language));
  document.documentElement.classList.add("dark");
  ReactDOM.createRoot(document.getElementById("root") as HTMLElement).render(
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
