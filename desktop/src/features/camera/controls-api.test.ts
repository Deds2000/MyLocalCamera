import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cancelPendingControls, setAeLock, setZoom, tapFocus } from "./controls-api";
import * as cameraApi from "./camera-api";

const store = { getState: () => ({ notifyCamera: vi.fn() }) } as never;

describe("controls-api", () => {
  beforeEach(() => vi.useFakeTimers());
  afterEach(() => {
    cancelPendingControls();
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it("debounce de 100 ms envia só o último valor do slider", () => {
    const spy = vi.spyOn(cameraApi, "setCameraValues").mockResolvedValue(true);
    setZoom(1, store); vi.advanceTimersByTime(50);
    setZoom(1.5, store); vi.advanceTimersByTime(50);
    setZoom(2, store);
    expect(spy).not.toHaveBeenCalled();
    vi.advanceTimersByTime(100);
    expect(spy).toHaveBeenCalledTimes(1);
    expect(spy.mock.calls[0]![0]).toEqual([{ key: "controls.zoom", value: 2 }]);
  });

  it("aeLock envia na hora", async () => {
    const spy = vi.spyOn(cameraApi, "setCameraValues").mockResolvedValue(true);
    await setAeLock(true, store);
    expect(spy).toHaveBeenCalledWith([{ key: "controls.aeLock", value: true }], store);
  });

  it("tapFocus é ação: envia 'x,y' e nunca marca pendente", async () => {
    const invoke = vi.fn().mockResolvedValue(undefined);
    const mark = vi.fn();
    const s = { getState: () => ({ markCameraPending: mark, notifyCamera: vi.fn() }) } as never;
    expect(await tapFocus(0.25, 1.5, s, { invoke } as never)).toBe(true);
    expect(invoke).toHaveBeenCalledWith("send_camera_set", { items: [{ key: "controls.focus.tap", value: "0.2500,1.0000" }] });
    expect(mark).not.toHaveBeenCalled();
  });

  it("tapFocus avisa quando o envio falha", async () => {
    const notify = vi.fn();
    const s = { getState: () => ({ notifyCamera: notify }) } as never;
    expect(await tapFocus(0.5, 0.5, s, { invoke: vi.fn().mockRejectedValue(new Error("x")) } as never)).toBe(false);
    expect(notify).toHaveBeenCalledWith("settingNotSent");
  });
});
