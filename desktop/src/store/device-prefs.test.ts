// UT-6.13 (PC): leitura, versão e restauração das preferências por aparelho.
import { beforeEach, describe, expect, it } from "vitest";
import type { CameraStateEvent } from "./camera-reconcile";
import { defaultPrefs, loadPrefs, restoreItems, savePrefs } from "./device-prefs";

const put = (text: string) => localStorage.setItem("lc.devicePrefs", text);

describe("device-prefs (UT-6.13)", () => {
  beforeEach(() => localStorage.clear());

  it("nada salvo", () => {
    expect(loadPrefs("a")).toBeNull();
  });

  it("sem versão completa com o padrão", () => {
    put('{"devices":{"a":{"fit":"cover"}}}');
    expect(loadPrefs("a")).toEqual({ ...defaultPrefs, fit: "cover" });
  });

  it("versão futura não é lida nem sobrescrita", () => {
    const original = '{"schemaVersion":99,"devices":{}}';
    put(original);
    expect(loadPrefs("a")).toBeNull();
    savePrefs("a", defaultPrefs);
    expect(localStorage.getItem("lc.devicePrefs")).toBe(original);
  });

  it("JSON quebrado", () => {
    put("{{{");
    expect(loadPrefs("a")).toBeNull();
  });

  it("tipo errado cai no padrão", () => {
    put('{"schemaVersion":1,"devices":{"a":{"rotation":{"back":45}}}}');
    expect(loadPrefs("a")?.rotation.back).toBe(0);
  });

  it("restauração pede só o que difere", () => {
    const state = {
      presentation: { mirror: { back: false, front: false }, rotation: { back: 0, front: 0 } },
    } as unknown as CameraStateEvent;
    expect(restoreItems(state, { ...defaultPrefs, mirror: { back: true, front: false } })).toEqual([
      { key: "presentation.mirror.back", value: true },
    ]);
  });
});
