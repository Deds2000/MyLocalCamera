import i18n, { type Resource } from "i18next";
import { initReactI18next } from "react-i18next";
import ptBR, { common as ptCommon, desktop as ptDesktop } from "./pt-BR.json";
import en, { common as enCommon, desktop as enDesktop } from "./en.json";

export const resources = { "pt-BR": { translation: ptBR }, en: { translation: en } } as const;
export type AppLanguage = "pt-BR" | "en";

export function detectLanguage(systemLang: string | undefined): AppLanguage {
  return systemLang?.toLowerCase().startsWith("pt") ? "pt-BR" : "en";
}

async function initI18n(lng: AppLanguage, resources: Resource) {
  const instance = i18n.createInstance();
  await instance.use(initReactI18next).init({
    resources,
    lng,
    fallbackLng: "en",
    interpolation: { escapeValue: false },
  });
  return instance;
}

export function createI18n(lng: AppLanguage = "pt-BR") {
  return initI18n(lng, resources);
}

export function createDesktopI18n(lng: AppLanguage = "pt-BR") {
  return initI18n(lng, {
    "pt-BR": { translation: { common: ptCommon, desktop: ptDesktop } },
    en: { translation: { common: enCommon, desktop: enDesktop } },
  });
}
