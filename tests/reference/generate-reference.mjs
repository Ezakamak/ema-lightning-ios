// SPDX-License-Identifier: Apache-2.0
// Runs the shipped Studio pipeline (text-preparation.js + normalizer.wasm + tts.js + ONNX Runtime Web
// 1.30.0 CPU/WASM, the exact bundled files) in Node and records every intermediate value the native
// engine must reproduce. No network: fetch is limited to local file: URLs.
// Usage: node tests/reference/generate-reference.mjs <out.json> [wav-dir]
import { readFileSync, writeFileSync, mkdirSync, cpSync, mkdtempSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { pathToFileURL, fileURLToPath } from 'node:url';

const [out, wavDir] = process.argv.slice(2);
if (!out) throw new Error('output path required');
const repo = fileURLToPath(new URL('../../', import.meta.url));
const work = mkdtempSync(join(tmpdir(), 'ema-ref-'));
cpSync(join(repo, 'App/Resources/EMA'), work, { recursive: true });
// Expose tts.js internals for comparison only; the shipped file is not modified.
const tts = readFileSync(join(work, 'tts.js'), 'utf8') + '\nexport { words, plan, gaussian, windows, blocks };\n';
writeFileSync(join(work, 'tts.js'), tts);
globalThis.fetch = async (url) => {
  const u = new URL(String(url));
  if (u.protocol !== 'file:') throw new Error('network access blocked: ' + u.href);
  const data = readFileSync(fileURLToPath(u));
  return { ok: true, status: 200, arrayBuffer: async () => data.buffer.slice(data.byteOffset, data.byteOffset + data.byteLength), json: async () => JSON.parse(data.toString('utf8')) };
};
const mod = await import(pathToFileURL(join(work, 'tts.js')).href);
const { EMA, RATE, words, plan, gaussian, windows } = mod;
const cases = JSON.parse(readFileSync(join(repo, 'tests/fixtures/ema-reference-cases.json'), 'utf8'));
const rules = JSON.parse(readFileSync(join(repo, 'App/Resources/EMA/pronunciations.json'), 'utf8'));
const t0 = performance.now();
const ema = await EMA.load('wasm', pathToFileURL(join(work, 'models') + '/').href);
const loadMs = performance.now() - t0;
const round = (a, n = 64) => Array.from(a.slice(0, n), (x) => Number(x.toPrecision(7)));
const sum = (a) => { let s = 0; for (const x of a) s += x; return s; };
const results = [];
for (const c of cases) {
  const speed = c.speed ?? 1, seed = c.seed ?? 42;
  const pieces = ema.pieces(c.text, speed, rules);
  const record = { id: c.id, text: c.text, speed, seed, pieces: pieces.map(([p, pause]) => ({ text: p, pause })), detail: [] };
  const D = ema.meta.latent_dim, hop = ema.meta.hop, nSteps = ema.meta.times.length;
  for (let k = 0; k < pieces.length; k++) {
    const piece = pieces[k][0];
    const ids = [...piece].map((ch) => ema.stoi.get(ch) ?? 1);
    const { cw, wstart } = words(piece);
    const ort = (await import(pathToFileURL(join(work, 'runtime/ort.wasm.min.mjs')).href));
    const { h, dur } = await ema.text.run({ ids: new ort.Tensor('int64', BigInt64Array.from(ids, BigInt), [1, ids.length]) });
    const durArr = await dur.getData();
    const p = plan(cw, wstart, durArr, speed);
    const noise = gaussian(seed * 1000003 + k)(nSteps * p.T * D);
    const { latents } = await ema.sound.run({ h, cg: new ort.Tensor('float32', p.cg, [1, p.cg.length]), fg: new ort.Tensor('float32', p.fg, [1, p.T]),
      cw: new ort.Tensor('int64', BigInt64Array.from(cw, BigInt), [1, cw.length]), fw: new ort.Tensor('int64', BigInt64Array.from(p.fw, BigInt), [1, p.T]),
      noise: new ort.Tensor('float32', noise, [1, nSteps, p.T, D]) });
    const lat = await latents.getData();
    record.detail.push({ ids, cw, wstart, dur: round(durArr, 4096), T: p.T, fw: Array.from(p.fw), cg: round(p.cg, 4096), fg: round(p.fg, 4096),
      noiseHead: round(noise, 16), noiseSum: sum(noise), latentHead: round(lat, 128), latentSum: sum(lat), latentAbsSum: sum(Array.from(lat, Math.abs)),
      windows: windows(p.T, k === 0 ? 25 : 100) });
  }
  const t1 = performance.now();
  const chunks = [];
  for await (const chunk of ema.stream(c.text, { speed, seed, preparedPieces: pieces })) chunks.push(chunk);
  const n = chunks.reduce((a, x) => a + x.length, 0);
  let e = 0, peak = 0, nonFinite = 0;
  for (const ch of chunks) for (const x of ch) { if (!Number.isFinite(x)) nonFinite++; e += x * x; peak = Math.max(peak, Math.abs(x)); }
  Object.assign(record, { samples: n, seconds: n / RATE, rms: Math.sqrt(e / Math.max(n, 1)), peak, nonFinite, chunkLengths: chunks.map((x) => x.length), synthesisMs: performance.now() - t1 });
  if (wavDir) {
    mkdirSync(wavDir, { recursive: true });
    const pcm = new Float32Array(n); let o = 0; for (const ch of chunks) { pcm.set(ch, o); o += ch.length; }
    writeFileSync(join(wavDir, `${c.id}.f32`), Buffer.from(pcm.buffer));
  }
  results.push(record);
}
writeFileSync(out, JSON.stringify({ generator: 'tests/reference/generate-reference.mjs', runtime: 'onnxruntime-web 1.30.0 wasm', loadMs, cases: results }, null, 1));
console.log(`reference: ${results.length} cases, load ${loadMs.toFixed(0)} ms`);
await ema.release();
