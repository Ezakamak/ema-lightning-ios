// SPDX-License-Identifier: Apache-2.0
// Antalia-2 Mini voice pack: the shipped JS pipeline (App/Resources/EMA/alt/antalia-*.js, run on the app's own
// onnxruntime-web 1.30 WASM runtime) against the reference audio and text the model authors publish for their Python package.
//   python3 scripts/voicepack/fetch_antalia.py --samples      (downloads + verifies the pinned files into build/antalia-pack)
//   node tests/test-antalia-pipeline.mjs [pack-dir]
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const pack = path.resolve(process.argv[2] ?? process.env.ANTALIA_PACK_DIR ?? path.join(root, 'build/antalia-pack'));
const assets = path.join(root, 'App/Resources/EMA');
if (!fs.existsSync(path.join(pack, 'reference/samples.json'))) {
  console.error(`Antalia paketi yok: ${pack}\nÖnce: python3 scripts/voicepack/fetch_antalia.py --samples`);
  process.exit(1);
}
const { loadAntalia, renderAntalia, pcm16Wav, applyPronunciations, VOICES, RATE, MODEL_FILES } =
  await import(pathToFileURL(path.join(assets, 'alt/antalia-pipeline.js')).href);
const ort = await import(pathToFileURL(path.join(assets, 'runtime/ort.wasm.min.mjs')).href);
ort.env.wasm.numThreads = 1; ort.env.wasm.proxy = false; ort.env.wasm.wasmPaths = path.join(assets, 'runtime') + '/';

// The pipeline must never reach the network: the files come from the injected reader only.
globalThis.fetch = () => { throw new Error('network access attempted'); };
const read = (dir, name) => { const b = fs.readFileSync(path.join(dir, name)); return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength); };
const get = async (name) => { assert.ok(MODEL_FILES.includes(name), `unexpected model file ${name}`); return read(pack, name); };

function parseWav(b) {
  const v = new DataView(b.buffer, b.byteOffset, b.byteLength);
  assert.equal(b.toString('ascii', 0, 4), 'RIFF'); assert.equal(b.toString('ascii', 8, 12), 'WAVE');
  let o = 12, rate = 0, bits = 0, channels = 0;
  while (o + 8 <= b.length) {
    const id = b.toString('ascii', o, o + 4), size = v.getUint32(o + 4, true);
    if (id === 'fmt ') { channels = v.getUint16(o + 10, true); rate = v.getUint32(o + 12, true); bits = v.getUint16(o + 22, true); }
    if (id === 'data') {
      assert.equal(bits, 16); const n = size / 2, out = new Float64Array(n);
      for (let i = 0; i < n; i++) out[i] = v.getInt16(o + 8 + 2 * i, true) / 32768;
      return { rate, channels, samples: out };
    }
    o += 8 + size + (size & 1);
  }
  throw new Error('no data chunk');
}
const readWav = (file) => parseWav(fs.readFileSync(file));
const snr = (ref, got) => {
  let s = 0, d = 0;
  for (let i = 0; i < ref.length; i++) { s += ref[i] ** 2; d += (ref[i] - got[i]) ** 2; }
  return 10 * Math.log10(s / Math.max(d, 1e-20));
};

assert.deepEqual(VOICES, ['antalia_erkek']);
assert.equal(RATE, 48000);
let t0 = performance.now();
const antalia = await loadAntalia(ort, get);
const loadMs = performance.now() - t0;
assert.equal(antalia.manifest.version, '1.0.1');
assert.equal(antalia.manifest.sample_rate, 48000);

// 1+2) The published samples: same normalised text, same length, same audio (fp32 graphs, seed 0, 8 steps, cfg 2.0).
const reference = JSON.parse(fs.readFileSync(path.join(pack, 'reference/samples.json'), 'utf8'));
assert.equal(reference.seed, 0); assert.equal(reference.steps, 8); assert.equal(reference.cfg, 2.0);
const report = [];
for (const sample of reference.samples) {
  t0 = performance.now();
  const result = await renderAntalia(antalia, sample.text);
  const ms = performance.now() - t0;
  assert.equal(result.modelText, sample.model_text, `${sample.file}: normalised text differs from the Python package`);
  const ref = readWav(path.join(pack, 'reference', sample.file));
  assert.equal(ref.rate, 48000); assert.equal(ref.channels, 1);
  assert.equal(result.audio.length, ref.samples.length, `${sample.file}: length differs`);
  const wav = parseWav(Buffer.from(pcm16Wav(result.audio))).samples;
  const db = snr(ref.samples, wav);
  const floor = sample.seconds > 10 ? 45 : 60; // the 13 s sample accumulates more float-order differences over 4 chunks
  assert.ok(db >= floor, `${sample.file}: SNR ${db.toFixed(1)} dB < ${floor} dB`);
  report.push(`${sample.file} ${db.toFixed(1)} dB  ${(result.audio.length / RATE).toFixed(2)} s  RTF ${(ms / 1000 / (result.audio.length / RATE)).toFixed(2)}`);
}

// 3) Deterministic: the same text and seed give bit-identical audio; another seed does not.
const a = await renderAntalia(antalia, 'Merhaba, bugün hava çok güzel.');
const b = await renderAntalia(antalia, 'Merhaba, bugün hava çok güzel.');
assert.deepEqual(Buffer.from(a.audio.buffer), Buffer.from(b.audio.buffer));
const c = await renderAntalia(antalia, 'Merhaba, bugün hava çok güzel.', { seed: 1 });
assert.notDeepEqual(Buffer.from(a.audio.buffer), Buffer.from(c.audio.buffer));

// 4) User pronunciation rules: whole word, case-insensitive (Turkish), applied before the normaliser.
assert.equal(applyPronunciations('Zorba geldi, zorbalık yok. ZORBA!', [{ word: 'zorba', pronunciation: 'merhaba' }]), 'merhaba geldi, zorbalık yok. merhaba!');
const rule = await renderAntalia(antalia, 'Bugün Qwxz geldi.', { pronunciations: [{ word: 'Qwxz', pronunciation: 'ayşe' }] });
assert.ok(rule.modelText.includes('ayşe') && !rule.modelText.includes('qwxz'), rule.modelText);

// 5) Numbers, dates and money are spoken as words; text without any letter yields no audio instead of noise.
const spoken = await renderAntalia(antalia, 'Toplam 1.250,75 TL, 3 taksit.');
assert.ok(!/\d/.test(spoken.modelText), spoken.modelText);
const none = await renderAntalia(antalia, '!!! ... ???');
assert.equal(none.audio.length, 0); assert.equal(none.chunks, 0);

// 6) Audio is finite, below full scale, and the WAV container is 48 kHz mono PCM16.
let peak = 0;
for (const x of a.audio) { assert.ok(Number.isFinite(x)); peak = Math.max(peak, Math.abs(x)); }
assert.ok(peak > 0.1 && peak < 1, `peak ${peak}`);
const bytes = pcm16Wav(a.audio), view = new DataView(bytes.buffer);
assert.equal(bytes.length, 44 + 2 * a.audio.length); assert.equal(view.getUint32(24, true), 48000); assert.equal(view.getUint16(22, true), 1);

// 7) Progress hooks used by the Worker: the model text arrives once before any audio, then one call per chunk, and the
// audio is the same as without hooks (the hooks only observe).
const seen = [];
const hooked = await renderAntalia(antalia, 'Merhaba, bugün hava çok güzel.', {
  onModelText: (t) => seen.push(['text', t]), onChunk: (done, total) => seen.push(['chunk', done, total]) });
assert.equal(seen[0][0], 'text'); assert.equal(seen[0][1], hooked.modelText);
assert.equal(seen.filter(([k]) => k === 'chunk').length, hooked.chunks);
assert.deepEqual(seen.at(-1), ['chunk', hooked.chunks, hooked.chunks]);
assert.deepEqual(Array.from(hooked.audio), Array.from(a.audio));

console.log(report.join('\n'));
console.log(`Antalia ardışık düzeni: ${reference.samples.length} referans örnek geçti; model yükleme ${loadMs.toFixed(0)} ms; RSS ${(process.memoryUsage().rss / 1048576).toFixed(0)} MB (Node, tek iş parçacığı WASM — cihaz DEĞİL)`);
