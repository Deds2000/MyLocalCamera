import { afterEach, describe, expect, it, vi } from "vitest";
import { installErrorObserver, type ErrorObserverWindow } from "./error-observer";

const cleanups: Array<() => void> = [];
const host = window as ErrorObserverWindow;

afterEach(() => {
  while (cleanups.length) cleanups.pop()?.();
  delete host.__LOCAL_CAMERA_ERROR_OBSERVER__;
});

function install() {
  const cleanup = installErrorObserver(window);
  cleanups.push(cleanup);
  return host.__LOCAL_CAMERA_ERROR_OBSERVER__!;
}

describe("privacy-safe error observer", () => {
  it("counts only console.error, error and unhandledrejection independently", () => {
    const api = install();
    console.warn("warning");
    window.dispatchEvent(new Event("error"));
    window.dispatchEvent(new Event("unhandledrejection"));
    console.error("synthetic error");

    expect(api.snapshot()).toEqual({
      status: "active",
      consoleErrorCount: 1,
      windowErrorCount: 1,
      unhandledRejectionCount: 1,
    });
  });

  it("forwards with the original receiver and does not retain or expose payloads", () => {
    const marker = "SECRET-SYNTHETIC-MARKER";
    const original = vi.fn(function (this: Console) {
      return this === console ? "forwarded" : "wrong receiver";
    });
    const previous = console.error;
    console.error = original;
    try {
      const api = install();
      expect(console.error(marker)).toBe("forwarded");
      const serialized = JSON.stringify(api.snapshot());
      expect(serialized).not.toContain(marker);
      expect(Object.keys(api.snapshot())).toEqual([
        "status",
        "consoleErrorCount",
        "windowErrorCount",
        "unhandledRejectionCount",
      ]);
      expect(original).toHaveBeenCalledWith(marker);
    } finally {
      cleanups.pop()?.();
      console.error = previous;
    }
  });

  it("reports inactive after console.error is replaced and restores globals on teardown", () => {
    const previous = console.error;
    const api = install();
    const replacement = vi.fn();
    console.error = replacement;
    expect(api.snapshot().status).toBe("inactive");
    cleanups.pop()?.();
    expect(console.error).toBe(replacement);
    console.error = previous;
    expect(host.__LOCAL_CAMERA_ERROR_OBSERVER__).toBeUndefined();
  });

  it("is idempotent and teardown prevents cross-test state", () => {
    const api = install();
    const secondCleanup = installErrorObserver(window);
    expect(host.__LOCAL_CAMERA_ERROR_OBSERVER__).toBe(api);
    secondCleanup();
    window.dispatchEvent(new Event("error"));
    expect(api.snapshot().windowErrorCount).toBe(1);
    cleanups.pop()?.();
    expect(host.__LOCAL_CAMERA_ERROR_OBSERVER__).toBeUndefined();
  });

  it("reports inactive if the public API is replaced", () => {
    const api = install();
    Object.defineProperty(host, "__LOCAL_CAMERA_ERROR_OBSERVER__", {
      configurable: true,
      value: { snapshot: () => api.snapshot() },
    });
    expect(api.snapshot().status).toBe("inactive");
  });

  it("publishes an inactive snapshot when console.error is unavailable", () => {
    const target = Object.create(window) as Window;
    Object.defineProperty(target, "console", { configurable: true, value: {} });
    const cleanup = installErrorObserver(target);
    const api = (target as ErrorObserverWindow).__LOCAL_CAMERA_ERROR_OBSERVER__;

    expect(api?.snapshot()).toEqual({
      status: "inactive",
      consoleErrorCount: 0,
      windowErrorCount: 0,
      unhandledRejectionCount: 0,
    });
    expect(cleanup).not.toThrow();
  });
});
