export type ErrorObserverSnapshot = Readonly<{
  status: "active" | "inactive";
  consoleErrorCount: number;
  windowErrorCount: number;
  unhandledRejectionCount: number;
}>;

export type ErrorObserverApi = {
  snapshot: () => ErrorObserverSnapshot;
};

export type ErrorObserverWindow = Window & {
  console?: Console;
  __LOCAL_CAMERA_ERROR_OBSERVER__?: ErrorObserverApi;
};

const API_KEY = "__LOCAL_CAMERA_ERROR_OBSERVER__" as const;

export function installErrorObserver(target: Window = window): () => void {
  const host = target as ErrorObserverWindow;
  let consoleCount = 0;
  let errorCount = 0;
  let rejectionCount = 0;
  let active = false;
  let originalError: Console["error"] | undefined;
  let wrapper: Console["error"] | undefined;
  let forwarding = false;
  let errorListenerAdded = false;
  let rejectionListenerAdded = false;

  const increment = (value: number) => Math.min(Number.MAX_SAFE_INTEGER, value + 1);
  const readCurrentError = (): Console["error"] | undefined => {
    try {
      return host.console?.error;
    } catch {
      return undefined;
    }
  };
  const api: ErrorObserverApi = {
    snapshot: () => {
      let apiIsCurrent = false;
      try {
        apiIsCurrent = host[API_KEY] === api;
      } catch {
        // A hostile or locked-down accessor makes the observer unavailable.
      }
      return Object.freeze({
        status: active && apiIsCurrent && readCurrentError() === wrapper ? "active" : "inactive",
        consoleErrorCount: consoleCount,
        windowErrorCount: errorCount,
        unhandledRejectionCount: rejectionCount,
      });
    },
  };
  const onError = () => {
    errorCount = increment(errorCount);
  };
  const onRejection = () => {
    rejectionCount = increment(rejectionCount);
  };

  try {
    if (host[API_KEY]) return () => undefined;
    const consoleObject = host.console;
    originalError = consoleObject?.error;
    if (!consoleObject || typeof originalError !== "function") {
      throw new TypeError("console.error unavailable");
    }
    wrapper = function (this: Console, ...args: unknown[]) {
      consoleCount = increment(consoleCount);
      if (forwarding) return undefined;
      forwarding = true;
      try {
        return Reflect.apply(originalError!, this, args);
      } finally {
        forwarding = false;
      }
    };
    consoleObject.error = wrapper;
    target.addEventListener("error", onError);
    errorListenerAdded = true;
    target.addEventListener("unhandledrejection", onRejection);
    rejectionListenerAdded = true;
    Object.defineProperty(host, API_KEY, { configurable: true, value: api });
    active = true;
  } catch {
    active = false;
    try {
      if (wrapper && readCurrentError() === wrapper && originalError) {
        host.console!.error = originalError;
      }
    } catch {
      // Installation failure must not escape through the optional observer.
    }
    if (errorListenerAdded) {
      try {
        target.removeEventListener("error", onError);
      } catch {
        // Best-effort cleanup.
      }
    }
    if (rejectionListenerAdded) {
      try {
        target.removeEventListener("unhandledrejection", onRejection);
      } catch {
        // Best-effort cleanup.
      }
    }
    try {
      Object.defineProperty(host, API_KEY, { configurable: true, value: api });
    } catch {
      // A locked-down window cannot expose the optional observer API.
    }
  }

  return () => {
    active = false;
    if (errorListenerAdded) {
      try {
        target.removeEventListener("error", onError);
      } catch {
        // Best-effort cleanup.
      }
      errorListenerAdded = false;
    }
    if (rejectionListenerAdded) {
      try {
        target.removeEventListener("unhandledrejection", onRejection);
      } catch {
        // Best-effort cleanup.
      }
      rejectionListenerAdded = false;
    }
    try {
      if (wrapper && originalError && readCurrentError() === wrapper) {
        host.console!.error = originalError;
      }
    } catch {
      // A replaced or locked-down console must not break teardown.
    }
    try {
      if (host[API_KEY] === api) delete host[API_KEY];
    } catch {
      // A replaced or locked-down API property must not break teardown.
    }
  };
}
