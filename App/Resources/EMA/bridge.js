// SPDX-License-Identifier: Apache-2.0
// Every callback belongs to one request and one worker instance. Stale callbacks are ignored.
let pending = null;
const emit = (data) => window.emaEmit?.(data);
// Every in-app engine (EMA, Enpe, Antalia) runs ONNX Runtime Web's SIMD WebAssembly build. Lockdown Mode removes
// WebAssembly from app web views (WebKit bug 273824: since iOS 17.4 even when the app is excluded), and the bare
// ReferenceError that followed told the user nothing. Check before a Worker is started and fail with a stable code.
// Must stay in step with EngineFailureAdvice.wasmUnavailableCode (SpeechCore).
const WASM_UNAVAILABLE = 'EMA_WASM_UNAVAILABLE';
const SIMD_PROBE = new Uint8Array([0, 97, 115, 109, 1, 0, 0, 0, 1, 5, 1, 96, 0, 1, 123, 3, 2, 1, 0, 10, 10, 1, 8, 0, 65, 0, 253, 15, 253, 98, 11]);
function webAssemblyProblem() {
  try {
    if (typeof WebAssembly !== 'object' || WebAssembly === null || typeof WebAssembly.instantiate !== 'function') return 'WebAssembly tanımlı değil';
    if (!WebAssembly.validate(SIMD_PROBE)) return 'WebAssembly SIMD desteklenmiyor';
    return null;
  } catch (error) { return String(error?.message || error); }
}
function assertWebAssembly() {
  const problem = webAssemblyProblem();
  if (problem) throw new Error(`${WASM_UNAVAILABLE}: Uygulama içi ses motoru bu cihazda WebAssembly kullanamıyor (${problem}).`);
}
function settle(state, error, result) {
  if (pending !== state) return;
  pending = null;
  clearTimeout(state.bootTimer); clearTimeout(state.overallTimer);
  state.worker?.terminate();
  if (error) state.reject(error); else state.resolve(result);
}
window.cancelSynthesis = (requestID) => {
  closeSession(requestID, new Error('Synthesis cancelled'));
  if (!pending || (requestID && pending.id !== requestID)) return;
  const state = pending;
  settle(state, new Error('Synthesis cancelled'));
};
window.synthesize = (text, requestID = crypto.randomUUID(), options = {}) => {
  if (pending) return Promise.reject(new Error('A synthesis request is already running'));
  return new Promise((resolve, reject) => {
    const state = { id: requestID, resolve, reject, worker: null, stage: 'worker' };
    pending = state;
    const report = (data) => emit({ ...data, requestID });
    const fail = (error) => {
      if (pending !== state) return;
      report({ kind: 'error', stage: state.stage, detail: String(error?.message || error), stack: error?.stack || '' });
      settle(state, error instanceof Error ? error : new Error(String(error)));
    };
    report({ stage: 'worker', status: 'running', detail: 'Worker constructor çağrılıyor' });
    try {
      assertWebAssembly();
      const url = new URL(options.workerFile || 'worker.js', import.meta.url);
      if (url.origin !== location.origin) throw new Error('Worker must be bundled on the local origin');
      url.searchParams.set('request', requestID);
      const worker = new Worker(url, { type: 'module' });
      state.worker = worker;
      state.bootTimer = setTimeout(() => fail(new Error('Worker hazır mesajı zaman aşımı')), options.bootTimeoutMs || 20000);
      state.overallTimer = setTimeout(() => fail(new Error('JavaScript synthesis promise zaman aşımı')), options.timeoutMs || 180000);
      worker.onmessage = ({ data }) => {
        if (pending !== state || data.requestID !== requestID) return;
        if (data.type === 'ready') {
          clearTimeout(state.bootTimer);
          report({ stage: 'worker', status: 'success', detail: 'Worker modülü yürütüldü ve hazır mesajı alındı' });
          state.stage = 'runtime';
          worker.postMessage({ text, pronunciations: options.pronunciations ?? [] });
        } else if (data.type === 'event') {
          if (data.status === 'running') state.stage = data.stage;
          report(data);
        } else if (data.type === 'error') {
          if (data.stage) state.stage = data.stage;
          const error = new Error(data.error || 'Worker error');
          if (data.stack) error.stack = data.stack;
          fail(error);
        } else if (data.type === 'result') {
          report({ stage: 'transfer', status: 'running', detail: 'WAV Worker’dan bridge’e ulaştı' });
          settle(state, null, data.result);
        }
      };
      worker.onerror = (event) => {
        event.preventDefault();
        const error = new Error(`${event.message || 'Worker script could not start'} (${event.filename || url.pathname}:${event.lineno || 0}:${event.colno || 0})`);
        error.stack = event.error?.stack || error.stack;
        fail(error);
      };
      worker.onmessageerror = () => fail(new Error('Worker message deserialization failed'));
    } catch (error) { fail(error); }
  });
};
// ---- Render session: one Worker (and its loaded ONNX sessions) serves many parts of a book ----
let session = null;
function closeSession(requestID, error) {
  if (!session || (requestID && session.id !== requestID)) return;
  const state = session;
  session = null;
  clearTimeout(state.bootTimer);
  state.worker?.terminate();
  for (const part of state.parts.values()) { clearTimeout(part.timer); part.reject(error || new Error('Session closed')); }
  state.parts.clear();
}
window.openSession = (requestID, options = {}) => new Promise((resolve, reject) => {
  if (pending || session) return reject(new Error('A synthesis request is already running'));
  const state = { id: requestID, worker: null, parts: new Map(), counter: 0, stage: 'worker' };
  session = state;
  const report = (data) => emit({ ...data, requestID });
  const fail = (error) => {
    if (session !== state) return;
    report({ kind: 'error', stage: state.stage, detail: String(error?.message || error), stack: error?.stack || '' });
    closeSession(requestID, error instanceof Error ? error : new Error(String(error)));
    reject(error instanceof Error ? error : new Error(String(error)));
  };
  report({ stage: 'worker', status: 'running', detail: 'Worker constructor çağrılıyor (oturum)' });
  try {
    assertWebAssembly();
    const url = new URL(options.workerFile || 'worker.js', import.meta.url);
    if (url.origin !== location.origin) throw new Error('Worker must be bundled on the local origin');
    url.searchParams.set('request', requestID);
    const worker = new Worker(url, { type: 'module' });
    state.worker = worker;
    state.bootTimer = setTimeout(() => fail(new Error('Worker hazır mesajı zaman aşımı')), options.bootTimeoutMs || 20000);
    worker.onmessage = ({ data }) => {
      if (session !== state || data.requestID !== requestID) return;
      if (data.type === 'ready') {
        clearTimeout(state.bootTimer);
        report({ stage: 'worker', status: 'success', detail: 'Worker modülü yürütüldü ve hazır mesajı alındı (oturum)' });
        state.stage = 'runtime';
        resolve(true);
      } else if (data.type === 'event') {
        if (data.status === 'running') state.stage = data.stage;
        report(data);
      } else if (data.type === 'error') {
        if (data.stage) state.stage = data.stage;
        const error = new Error(data.error || 'Worker error');
        if (data.stack) error.stack = data.stack;
        const part = state.parts.get(data.partID);
        if (part) { state.parts.delete(data.partID); clearTimeout(part.timer); part.reject(error); }
        fail(error);
      } else if (data.type === 'result') {
        const part = state.parts.get(data.partID);
        if (!part) return;
        state.parts.delete(data.partID);
        clearTimeout(part.timer);
        part.resolve(data.result);
      }
    };
    worker.onerror = (event) => {
      event.preventDefault();
      const error = new Error(`${event.message || 'Worker script could not start'} (${event.filename || url.pathname}:${event.lineno || 0}:${event.colno || 0})`);
      error.stack = event.error?.stack || error.stack;
      fail(error);
    };
    worker.onmessageerror = () => fail(new Error('Worker message deserialization failed'));
  } catch (error) { fail(error); }
});
window.sessionSynthesize = (requestID, text, pronunciations = [], timeoutMs = 180000) => new Promise((resolve, reject) => {
  const state = session;
  if (!state || state.id !== requestID || !state.worker) return reject(new Error('No open synthesis session'));
  if (state.parts.size) return reject(new Error('A part is already being synthesized'));
  const partID = ++state.counter;
  const timer = setTimeout(() => {
    if (!state.parts.has(partID)) return;
    state.parts.delete(partID);
    reject(new Error('JavaScript synthesis promise zaman aşımı'));
  }, timeoutMs);
  state.parts.set(partID, { resolve, reject, timer });
  state.worker.postMessage({ text, pronunciations, partID });
});
window.emaReady = true;
if (!window.__EMA_HIDE_READY__) emit({ stage: 'bridge', status: 'success', detail: 'synthesize ve cancelSynthesis işlevleri hazır' });
