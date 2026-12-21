// SPDX-License-Identifier: Apache-2.0
// Antalia-2 Mini pipeline for EMA Lightning iOS: model files -> sessions -> raw text to 48 kHz audio.
// Shared by the Worker (antalia-worker.js) and the Node tests (tests/test-antalia-pipeline.mjs), so the code that is
// tested is the code that ships. The onnxruntime module and the file reader are injected; nothing is fetched here.
import { Engine, speak, SAMPLE_RATE } from "./antalia-engine.js";
import { loadFrontendFromBytes } from "./antalia-frontend.js";

export const VOICES = ["antalia_erkek"];
export const RATE = SAMPLE_RATE; // 48 kHz: the rate every EMA recording, stitcher and exporter uses, so no resampling
// All four graphs in fp32 (31.3 MB with the frontend data): the audio equals the released Python package up to 16-bit rounding
// (67-71 dB SNR on its seven short published samples, 51 dB on the 13 s one; tests/test-antalia-pipeline.mjs). The Space's default "mixed" set uses the fp16
// vocoder (7.9 MB smaller) but measured only 20-54 dB SNR against the same samples, so it is not used here.
export const MODEL_FILES = ["manifest.json", "text.onnx", "cond.onnx", "flow.onnx", "vocoder.onnx", "frontend-data.json.gz"];

/** User pronunciation rules ({word, pronunciation}) are plain respellings: whole-word, case-insensitive (same rule as the
 * Enpe voices), applied before the Antalia text normaliser reads the text. */
export function applyPronunciations(text, rules) {
  let out = text;
  for (const rule of rules ?? []) {
    if (typeof rule?.word !== "string" || typeof rule?.pronunciation !== "string" || !rule.word.trim()) continue;
    const escaped = rule.word.trim().replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const re = new RegExp(`(^|[^\\p{L}\\p{N}])${escaped}(?=[^\\p{L}\\p{N}]|$)`, "giu");
    out = out.replace(re, (_, lead) => lead + rule.pronunciation);
  }
  return out;
}

/** get(name) -> ArrayBuffer of a downloaded, hash-verified pack file. stage(name, status, detail) reports progress. */
export async function loadAntalia(ort, get, stage = () => {}) {
  stage("textModel", "running", "Antalia: model dosyaları okunuyor");
  const manifest = JSON.parse(new TextDecoder().decode(await get("manifest.json")));
  const buffers = {};
  for (const name of ["text", "cond", "flow", "vocoder"]) buffers[name] = await get(`${name}.onnx`);
  stage("textModel", "success", "Metin, koşul ve akış modelleri okundu");
  stage("normalizer", "running", "Antalia: Türkçe metin ön yüzü (sözlük + sembol tablosu)");
  const frontend = await loadFrontendFromBytes(await get("frontend-data.json.gz"));
  stage("normalizer", "success", "Sayı, tarih, kısaltma ve yabancı sözcük kuralları hazır");
  stage("soundModel", "running", "Antalia: ONNX oturumları oluşturuluyor");
  const engine = await Engine.create(ort, buffers, manifest, ["wasm"]);
  stage("soundModel", "success", "Akış ve vokoder modelleri hazır");
  return { engine, frontend, manifest };
}

/** Raw text -> { audio: Float32Array (48 kHz mono, EQ + de-esser + limiter applied), modelText, chunks }. */
export async function renderAntalia({ engine, frontend }, text, { pronunciations = [], seed = 0, steps, speed,
                                                                  onModelText = () => {}, onChunk = () => {} } = {}) {
  const modelText = frontend.modelText(applyPronunciations(text, pronunciations));
  onModelText(modelText);
  const parts = [];
  let length = 0, chunks = 0;
  for await (const { audio, count } of speak(engine, modelText, { seed, steps, speed })) {
    parts.push(audio); length += audio.length; chunks = count;
    onChunk(parts.length, count);
  }
  const audio = new Float32Array(length);
  let offset = 0;
  for (const part of parts) { audio.set(part, offset); offset += part.length; }
  return { audio, modelText, chunks };
}

export function pcm16Wav(samples, rate = RATE) {
  const bytes = new Uint8Array(44 + samples.length * 2), view = new DataView(bytes.buffer);
  const tag = (offset, text) => { for (let i = 0; i < text.length; i++) view.setUint8(offset + i, text.charCodeAt(i)); };
  tag(0, "RIFF"); view.setUint32(4, 36 + samples.length * 2, true); tag(8, "WAVE"); tag(12, "fmt ");
  view.setUint32(16, 16, true); view.setUint16(20, 1, true); view.setUint16(22, 1, true);
  view.setUint32(24, rate, true); view.setUint32(28, rate * 2, true); view.setUint16(32, 2, true); view.setUint16(34, 16, true);
  tag(36, "data"); view.setUint32(40, samples.length * 2, true);
  for (let i = 0, o = 44; i < samples.length; i++, o += 2) {
    const c = Math.max(-1, Math.min(1, samples[i]));
    view.setInt16(o, c < 0 ? c * 0x8000 : c * 0x7FFF, true);
  }
  return bytes;
}
