/* Temporary probe for the isolated LT-3.02 desktop. Keep only known timings. */
(() => {
  const api = window.__TAURI_INTERNALS__;
  const nativeFetch = window.fetch;
  const commands = new Map([
    ['plugin:window|is_minimized', 'windowQuery'],
    ['resume_preview', 'resume'],
    ['plugin:__TAURI_CHANNEL__|fetch', 'channelFetch'],
  ].map(([command, label]) => [api.convertFileSrc(command, 'ipc'), label]));
  let boundary = null;
  let timing = null;

  function currentTiming() {
    const start = window.__F310.resumeStartAt;
    if (start === null) return null;
    if (start !== boundary) {
      boundary = start;
      timing = { windowQuery: [], resume: [], channelFetch: [], resizeMs: null };
    }
    return timing;
  }

  function timedFetch(url) {
    const kind = commands.get(url);
    const samples = kind ? currentTiming()?.[kind] : null;
    if (!samples || samples.length === 4) return Reflect.apply(nativeFetch, this, arguments);

    const start = boundary;
    const sample = { startMs: performance.now() - start, responseMs: null, ok: null };
    samples.push(sample);
    const response = Reflect.apply(nativeFetch, this, arguments);
    response.then(
      result => {
        sample.responseMs = performance.now() - start;
        sample.ok = result.ok;
      },
      () => { sample.ok = false; },
    );
    return response;
  }

  window.fetch = timedFetch;
  if (window.fetch !== timedFetch) return false;
  window.addEventListener('resize', () => {
    const current = currentTiming();
    if (current && current.resizeMs === null) current.resizeMs = performance.now() - boundary;
  });
  window.__F310.readResumeIpc = currentTiming;
  return true;
})();
