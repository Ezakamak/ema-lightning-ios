// onnxruntime-web (WASM, uygulamanın paketlediği ort 1.30 çalışma zamanı) ile Node'da INT8 Yazgı paketini çalıştırır:
// (karşılaştırma ölçütü: 1. düzey kodu ve 16 kodun tamamı; referans aynı paketin python-ORT açgözlü çıktısı)
// açgözlü üretim (gürültü=0), kare başına süre, tepe RSS. Kullanım: node 11_ortweb_node.mjs <paket_dizini> <case.json> <ort_runtime_dizini>
import fs from 'node:fs'; import path from 'node:path'; import { pathToFileURL } from 'node:url';
const [pkg, casePath, rt] = process.argv.slice(2);
const ort = await import(pathToFileURL(path.join(rt, 'ort.wasm.min.mjs')).href);
ort.env.wasm.numThreads = 1; ort.env.wasm.wasmPaths = pathToFileURL(rt + '/').href; ort.env.wasm.proxy = false;
const rssMB = () => Math.round(process.memoryUsage().rss / 1048576);
let peak = 0; const tick = setInterval(() => { peak = Math.max(peak, rssMB()); }, 20);
const opts = { executionProviders: ['wasm'], graphOptimizationLevel: 'all', enableCpuMemArena: false, enableMemPattern: false };
const load = async (n) => ort.InferenceSession.create(new Uint8Array(fs.readFileSync(path.join(pkg, n))), opts);
const t0 = performance.now();
const pe = await load('prefix_embed.onnx'), tk = await load('talker.onnx'), tl = await load('tail.onnx'), cd = await load('codec_decoder.onnx');
const loadMs = performance.now() - t0; const rssLoad = rssMB();
// ses jetonları: npz yerine Python'dan çıkarılmış .bin (float32 [4,512])
const vt = new Float32Array(fs.readFileSync(path.join(pkg, 'voice_male-01.f32.bin')).buffer.slice(0));
const C = JSON.parse(fs.readFileSync(casePath, 'utf8'));
const F = (a, d) => new ort.Tensor('float32', a, d), I = (a, d) => new ort.Tensor('int64', BigInt64Array.from(a.map(BigInt)), d);
const SAMPLE = process.env.SAMPLE === '1'; const OUTDIR = process.env.WASM_OUT || null;
function rng(seed) { let a = seed >>> 0; return () => { a = (a + 0x6D2B79F5) >>> 0; let t = a; t = Math.imul(t ^ (t >>> 15), t | 1); t ^= t + Math.imul(t ^ (t >>> 7), t | 61); return ((t ^ (t >>> 14)) >>> 0) / 4294967296; }; }
const gum = (r, n) => { const g = new Float32Array(n); for (let i = 0; i < n; i++) { const u = Math.min(1, Math.max(1e-10, r())); g[i] = -Math.log(-Math.log(u)); } return g; };
const out = { load_ms: Math.round(loadMs), rss_after_load_mb: rssLoad, cases: [] };
for (const c of C.cases) {
  const tg = performance.now(); let tTalk = 0, tTail = 0;
  let x = (await pe.run({ voice_tokens: F(vt, [1, 4, 512]), text_ids: I(c.ids, [1, c.ids.length]) })).x;
  let pk = F(new Float32Array(0), [12, 1, 8, 0, 64]), pv = F(new Float32Array(0), [12, 1, 8, 0, 64]);
  const r0 = rng(0); let nf = F(new Float32Array(2049), [1, 2049]), nr = F(new Float32Array(15 * 2048), [15, 2048]);
  const one = F(new Float32Array([SAMPLE ? 1 / 0.8 : 1]), []), onep = F(new Float32Array([SAMPLE ? 1 / 0.3 : 1]), []); const frames = [];
  for (let i = 0; i < 40 + 2 * c.ids.length; i++) {
    if (SAMPLE) { nf = F(gum(r0, 2049), [1, 2049]); nr = F(gum(r0, 15 * 2048), [15, 2048]); }
    let a = performance.now();
    const r = await tk.run({ x, past_k: pk, past_v: pv }); pk = r.present_k; pv = r.present_v; let b = performance.now(); tTalk += b - a;
    const t = await tl.run({ h: r.h, noise_first: nf, noise_rest: nr, inv_t: one, inv_tp: onep }); tTail += performance.now() - b;
    if (t.eos.data[0]) break; frames.push(Array.from(t.frame.data, Number)); x = t.next_x;
  }
  const T = frames.length; const flat = new Array(16 * T); for (let q = 0; q < 16; q++) for (let k = 0; k < T; k++) flat[q * T + k] = frames[k][q];
  const tc = performance.now(); const au = (await cd.run({ codes: I(flat, [1, 16, T]) })).audio; const tCodec = performance.now() - tc;
  const total = performance.now() - tg; if (OUTDIR) { fs.writeFileSync(path.join(OUTDIR, `wasm_${out.cases.length}.f32`), Buffer.from(au.data.buffer, au.data.byteOffset, au.data.byteLength)); } const audioSec = au.dims[1] / 24000;
  const ref = c.ref_codes; let same = 0, same1 = 0; for (let k = 0; k < Math.min(T, ref.length); k++) { if (frames[k].every((v, q) => v === ref[k][q])) same++; if (frames[k][0] === ref[k][0]) same1++; }
  out.cases.push({ text: c.text, frames: T, audio_s: +audioSec.toFixed(2), total_s: +(total / 1000).toFixed(2), rtf: +(total / 1000 / audioSec).toFixed(2), talker_s: +(tTalk / 1000).toFixed(2), tail_s: +(tTail / 1000).toFixed(2), codec_s: +(tCodec / 1000).toFixed(2), frames_equal_16codes: `${same}/${ref.length}`, first_code_equal: `${same1}/${ref.length}`, ref_frames: ref.length });
}
clearInterval(tick); out.peak_rss_mb = Math.max(peak, rssMB());
console.log(JSON.stringify(out, null, 1));
