/* Dev-only, temporary AT-3.06 probe. Install before mock/preview starts. */
(() => {
  const w = window;
  const fail = code => ({ ok: false, code });
  const api = w.__TAURI_INTERNALS__;
  const callbacks = api && api.callbacks;
  if (!(callbacks instanceof Map)) return fail('callbacks-not-map');

  const originalSet = callbacks.set;
  const setDescriptor = Object.getOwnPropertyDescriptor(callbacks, 'set');
  const originalDelete = callbacks.delete;
  const deleteDescriptor = Object.getOwnPropertyDescriptor(callbacks, 'delete');
  const blobDescriptor = Object.getOwnPropertyDescriptor(w, 'Blob');
  const bitmapDescriptor = Object.getOwnPropertyDescriptor(w, 'createImageBitmap');
  const drawProto = w.CanvasRenderingContext2D && w.CanvasRenderingContext2D.prototype;
  const drawDescriptor = drawProto && Object.getOwnPropertyDescriptor(drawProto, 'drawImage');
  if (typeof originalSet !== 'function' || typeof originalDelete !== 'function' || !blobDescriptor ||
      typeof w.Blob !== 'function' || typeof w.createImageBitmap !== 'function' ||
      !drawDescriptor || typeof drawDescriptor.value !== 'function')
    return fail('native-api-unavailable');

  const received = new WeakMap(), blobIds = new WeakMap(), bitmapIds = new WeakMap();
  const drawn = [], drawTimestamps = [], resumed = [];
  let nextId = 0, lastReceivedId = 0, hiddenCount = 0;
  let lastDrawnId = 0, lastResumedId = 0;
  let uniqueDrawCount = 0, resumedFrameCount = 0;
  let serverStatsCount = 0, serverFpsSum = 0, serverDroppedFrames = 0;
  let visibleInterleaved = 0, visibleAt = null, visibleBoundaryId = null;
  let firstFreshReceiveAt = null, firstFreshDrawAt = null, expectHidden = false, resumeArmed = false;
  let installedSet = null, installedDelete = null, installedBlob = null, installedBitmap = null, installedDraw = null;
  let listener = null, listenerInstalled = false;

  const mark = value => {
    if (value?.event === 'session://stats') {
      const { fps, lost } = value.payload ?? {};
      if (Number.isFinite(fps) && fps >= 0 && Number.isSafeInteger(lost) && lost >= 0) {
        serverStatsCount++;
        serverFpsSum += fps;
        serverDroppedFrames += lost;
      }
    }
    const message = value && value.message;
    if (message instanceof ArrayBuffer) {
      const id = ++nextId;
      received.set(message, id);
      lastReceivedId = id;
      if (visibleBoundaryId !== null && id > visibleBoundaryId && firstFreshReceiveAt === null)
        firstFreshReceiveAt = performance.now();
    }
  };
  const wrapCallback = callback => {
    if (typeof callback !== 'function' || callback[wrappedMarker]) return callback;
    const wrapped = function (value) {
      mark(value);
      return Reflect.apply(callback, this, arguments);
    };
    Object.defineProperty(wrapped, wrappedMarker, { value: true });
    return wrapped;
  };
  const originals = new Map();
  const wrappedCallbacks = new Map();
  const wrappedMarker = Symbol('F3-T10 preview probe callback');
  try {
    callbacks.forEach((callback, key) => {
      originals.set(key, callback);
      const wrapped = wrapCallback(callback);
      wrappedCallbacks.set(key, wrapped);
      callbacks.set(key, wrapped);
    });
    installedSet = function (key, callback) {
      originals.set(key, callback);
      const wrapped = wrapCallback(callback);
      wrappedCallbacks.set(key, wrapped);
      return Reflect.apply(originalSet, this, [key, wrapped]);
    };
    Object.defineProperty(installedSet, '__f310Probe', { value: true });
    callbacks.set = installedSet;
    if (callbacks.set !== installedSet) throw new Error('callbacks-set');
    installedDelete = function (key) {
      const deleted = Reflect.apply(originalDelete, this, arguments);
      if (this === callbacks && deleted) {
        originals.delete(key);
        wrappedCallbacks.delete(key);
      }
      return deleted;
    };
    callbacks.delete = installedDelete;
    if (callbacks.delete !== installedDelete) throw new Error('callbacks-delete');

    const NativeBlob = w.Blob;
    installedBlob = new Proxy(NativeBlob, {
      construct(target, parts, newTarget) {
        let id = null;
        const blobParts = Array.isArray(parts[0]) ? parts[0] : [];
        for (const part of blobParts) {
          if (part instanceof ArrayBuffer) id = received.get(part);
          else if (ArrayBuffer.isView(part)) id = received.get(part.buffer);
          else if (part && typeof part === 'object') id = blobIds.get(part);
          if (id !== undefined && id !== null) break;
        }
        const blob = Reflect.construct(target, parts, newTarget);
        if (id !== undefined && id !== null) blobIds.set(blob, id);
        return blob;
      }
    });
    Object.defineProperty(w, 'Blob', { ...blobDescriptor, value: installedBlob });

    const nativeBitmap = w.createImageBitmap;
    installedBitmap = function (source) {
      const id = source && typeof source === 'object' ? blobIds.get(source) : undefined;
      const result = Reflect.apply(nativeBitmap, w, arguments);
      result.then(bitmap => {
        if (id !== undefined && id !== null && bitmap && typeof bitmap === 'object')
          bitmapIds.set(bitmap, id);
      }, () => {});
      return result;
    };
    Object.defineProperty(w, 'createImageBitmap', { ...bitmapDescriptor, value: installedBitmap });

    const nativeDraw = drawDescriptor.value;
    installedDraw = function (source) {
      const result = Reflect.apply(nativeDraw, this, arguments);
      if (this.canvas && this.canvas.dataset &&
          this.canvas.dataset.testid === 'preview-image' && source && typeof source === 'object') {
        const id = bitmapIds.get(source);
        if (id !== undefined && id > lastDrawnId) {
          const drawTimestamp = performance.now();
          lastDrawnId = id;
          uniqueDrawCount++;
          if (drawn.length < 4096) {
            drawn.push(id);
            drawTimestamps.push(drawTimestamp);
          }
          if (visibleAt !== null && visibleBoundaryId !== null && id > visibleBoundaryId) {
            if (firstFreshDrawAt === null) firstFreshDrawAt = performance.now();
            if (id > lastResumedId) {
              lastResumedId = id;
              resumedFrameCount++;
              if (resumed.length < 4096) resumed.push(id);
            }
          }
        }
      }
      return result;
    };
    Object.defineProperty(drawProto, 'drawImage', { ...drawDescriptor, value: installedDraw });

    listener = () => {
      if (document.hidden) {
        hiddenCount++;
        return;
      }
      if (expectHidden) visibleInterleaved++;
      if (resumeArmed) {
        visibleAt = performance.now();
        visibleBoundaryId = lastReceivedId;
        firstFreshReceiveAt = null;
        firstFreshDrawAt = null;
        resumed.length = 0;
        lastResumedId = visibleBoundaryId;
        resumeArmed = false;
      }
    };
    document.addEventListener('visibilitychange', listener);
    listenerInstalled = true;
  } catch (_) {
    // Roll back only the exact instrumentation values we installed.
    try { if (callbacks.set === installedSet) setDescriptor ? Object.defineProperty(callbacks, 'set', setDescriptor) : delete callbacks.set; } catch (_) {}
    try { if (callbacks.delete === installedDelete) deleteDescriptor ? Object.defineProperty(callbacks, 'delete', deleteDescriptor) : delete callbacks.delete; } catch (_) {}
    try { if (w.Blob === installedBlob) Object.defineProperty(w, 'Blob', blobDescriptor); } catch (_) {}
    try { if (w.createImageBitmap === installedBitmap) Object.defineProperty(w, 'createImageBitmap', bitmapDescriptor); } catch (_) {}
    try { if (drawProto.drawImage === installedDraw) Object.defineProperty(drawProto, 'drawImage', drawDescriptor); } catch (_) {}
    try { if (listenerInstalled) document.removeEventListener('visibilitychange', listener); } catch (_) {}
    for (const [key, callback] of originals) {
      try {
        if (callbacks.get(key) === wrappedCallbacks.get(key))
          originalSet.call(callbacks, key, callback);
      } catch (_) {}
    }
    return fail('install-failed');
  }

  const state = {
    ok: true, drawnFrameIds: drawn, drawTimestamps, resumedFrameIds: resumed,
    get uniqueDrawCount() { return uniqueDrawCount; },
    get resumedFrameCount() { return resumedFrameCount; },
    get lastReceivedId() { return lastReceivedId; },
    get hiddenCount() { return hiddenCount; },
    get visibleInterleaved() { return visibleInterleaved; },
    get visibleAt() { return visibleAt; },
    get visibleBoundaryId() { return visibleBoundaryId; },
    get serverStats() { return { count: serverStatsCount, fpsSum: serverFpsSum, dropped: serverDroppedFrames }; },
    get firstFreshReceiveAt() { return firstFreshReceiveAt; },
    get trackedCallbacks() { return originals.size; },
    get firstFreshDrawAt() { return firstFreshDrawAt; },
    get resumeStartAt() { return visibleAt; },
    get expectHidden() { return expectHidden; }, set expectHidden(v) { expectHidden = !!v; },
    get resumeArmed() { return resumeArmed; }, set resumeArmed(v) { resumeArmed = !!v; },
    markResumeStart() {
      visibleAt = performance.now();
      visibleBoundaryId = lastReceivedId;
      firstFreshReceiveAt = null;
      firstFreshDrawAt = null;
      resumed.length = 0;
      lastResumedId = visibleBoundaryId;
      resumeArmed = false;
      return { startedAt: visibleAt, boundaryId: visibleBoundaryId };
    },
    restore() {
      let ok = true;
      const same = (a, b) => a == null || b == null ? a === b :
        a.value === b.value && a.get === b.get &&
        a.set === b.set && a.writable === b.writable && a.enumerable === b.enumerable &&
        a.configurable === b.configurable;
      const prop = (obj, key, installed, original) => {
        const current = Object.getOwnPropertyDescriptor(obj, key);
        if (current && current.value === installed) {
          try {
            if (original) Object.defineProperty(obj, key, original);
            else delete obj[key];
          } catch (_) { return false; }
          const after = Object.getOwnPropertyDescriptor(obj, key);
          return original ? same(after, original) : !after;
        }
        return same(current, original);
      };
      if (!prop(callbacks, 'set', installedSet, setDescriptor) ||
          !prop(callbacks, 'delete', installedDelete, deleteDescriptor) ||
          !prop(w, 'Blob', installedBlob, blobDescriptor) ||
          !prop(w, 'createImageBitmap', installedBitmap, bitmapDescriptor) ||
          !prop(drawProto, 'drawImage', installedDraw, drawDescriptor)) ok = false;
      if (listenerInstalled) {
        try { document.removeEventListener('visibilitychange', listener); listenerInstalled = false; }
        catch (_) { ok = false; }
      }
      for (const [key, callback] of originals) {
        try {
          if (!callbacks.has(key)) continue;
          const current = callbacks.get(key);
          if (current === callback) continue;
          if (current === wrappedCallbacks.get(key)) originalSet.call(callbacks, key, callback);
          else ok = false;
        } catch (_) { ok = false; }
      }
      return ok;
    }
  };
  w.__F310 = state;
  return { ok: true };
})();
