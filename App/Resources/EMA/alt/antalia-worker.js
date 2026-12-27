// SPDX-License-Identifier: Apache-2.0
// Worker for the optional Antalia-2 Mini voice. Same message protocol as ../worker.js and enpe-worker.js (ready / event /
// error / result), so the existing bridge, render session and Swift validation are reused unchanged. The model files are the
// user-downloaded, hash-verified files served from ../models-antalia/ by the local loopback server; nothing is fetched from
// the internet.
import { VOICES, RATE, loadAntalia, renderAntalia, pcm16Wav } from './antalia-pipeline.js';
import { applyPronunciations } from '../text-preparation.js'; // the dictionary matcher of the EMA voice and of the native engines
const params = new URL(self.location.href).searchParams;
const requestID = params.get('request');
const voice = params.get('voice');
let currentStage = 'worker';
for (const level of ['warn', 'error']) {
  const original = console[level].bind(console);
  console[level] = (...args) => {
    original(...args);
    self.postMessage({ type: 'event', requestID, kind: 'log', stage: currentStage,
      detail: `Worker console.${level}: ${args.filter(x => typeof x === 'string').join(' ').slice(0, 2000)}` });
  };
}
const stage = (name, status, detail = '') => {
  if (status === 'running') currentStage = name;
  self.postMessage({ type: 'event', requestID, stage: name, status, detail });
};
const progress = (name, detail) => self.postMessage({ type: 'event', requestID, kind: 'progress', stage: name, detail });
const fail = (error, partID) => self.postMessage({ type: 'error', requestID, partID, stage: currentStage,
  error: String(error?.message || error), stack: error?.stack || '' });
let enginePromise = null;
async function load() {
  stage('runtime', 'running', 'ONNX Runtime Web (WASM)');
  const ort = await import(new URL('../runtime/ort.wasm.min.mjs', import.meta.url).href);
  ort.env.wasm.numThreads = 1;
  ort.env.wasm.proxy = false;
  ort.env.wasm.wasmPaths = new URL('../runtime/', import.meta.url).href;
  stage('runtime', 'success', 'ONNX Runtime Web hazır');
  const base = new URL('../models-antalia/', import.meta.url).href;
  const get = async (name) => {
    const res = await fetch(base + name);
    if (!res.ok) throw new Error(`${name}: HTTP ${res.status}`);
    return res.arrayBuffer();
  };
  return loadAntalia(ort, get, (name, status, detail) => stage(name, status, detail));
}
self.addEventListener('unhandledrejection', (e) => { e.preventDefault(); fail(e.reason); });
self.postMessage({ type: 'ready', requestID });
self.onmessage = async ({ data }) => {
  try {
    if (!VOICES.includes(voice)) throw new Error('Unknown voice');
    if (typeof data.text !== 'string' || !data.text.trim() ||
        [...new Intl.Segmenter('tr', { granularity: 'grapheme' }).segment(data.text)].length > 1000)
      throw new Error('Invalid text (maximum 1000 user-visible characters)');
    const antalia = await (enginePromise ??= load());
    stage('normalization', 'running');
    // The text frontend and the synthesis run inside one call; report them as separate stages so the synthesis is not
    // timed by the normalisation watchdog, and send progress per chunk so a long text on a slow device is not cut off.
    const rendered = await renderAntalia(antalia, applyPronunciations(data.text, data.pronunciations ?? []), {
      onModelText: (modelText) => {
        if (!modelText.trim()) throw new Error('Metinde okunabilir Türkçe sözcük bulunamadı.');
        stage('normalization', 'success', 'Model metni hazır; metin loglanmadı');
        stage('synthesis', 'running');
      },
      onChunk: (done, total) => progress('synthesis', `parça ${done}/${total}`),
    });
    if (!rendered.modelText.trim() || !rendered.chunks) throw new Error('Metinde okunabilir Türkçe sözcük bulunamadı.');
    const audio = rendered.audio;
    let energy = 0, peak = 0;
    for (const x of audio) {
      if (!Number.isFinite(x)) throw new Error('Model returned non-finite audio');
      energy += x * x; peak = Math.max(peak, Math.abs(x));
    }
    if (audio.length > RATE * 180) throw new Error('Audio exceeds the 180 second memory limit');
    if (audio.length < RATE / 10 || peak < 1e-5) throw new Error('Model returned empty/silent audio');
    stage('synthesis', 'success', `${audio.length} sonlu ses örneği doğrulandı`);
    stage('wav', 'running');
    const bytes = pcm16Wav(audio);
    if (bytes.length !== 44 + 2 * audio.length) throw new Error('WAV length validation failed');
    let binary = '';
    for (let i = 0; i < bytes.length; i += 8192) binary += String.fromCharCode(...bytes.subarray(i, i + 8192));
    stage('wav', 'success', 'PCM16 WAV ve base64 hazır');
    self.postMessage({ type: 'result', requestID, partID: data.partID, result: { wav: btoa(binary), samples: audio.length,
      sampleRate: RATE, rms: Math.sqrt(energy / audio.length), peak, normalized: rendered.modelText, stats: {} } });
  } catch (error) { fail(error, data?.partID); }
};
