// SPDX-License-Identifier: Apache-2.0
// Compares the bundled normalizer.wasm with the native Rust C ABI build on a fixed corpus.
// Usage: node tests/test-normalizer-parity.mjs <path-to-native-parity-binary> [report.json]
import { readFileSync, writeFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { fromInstance } from '../App/Resources/EMA/normalizer.js';
const [binary, report] = process.argv.slice(2);
if (!binary) throw new Error('native parity binary path required');
const corpus = readFileSync(new URL('./fixtures/normalizer-parity-corpus.txt', import.meta.url), 'utf8').split('\n').filter(Boolean);
const { instance } = await WebAssembly.instantiate(readFileSync(new URL('../App/Resources/EMA/models/normalizer.wasm', import.meta.url)), {});
const wasm = fromInstance(instance);
const native = execFileSync(binary, { input: corpus.join('\0'), maxBuffer: 64 << 20 }).toString('utf8').split('\0');
if (native.length !== corpus.length) throw new Error(`native returned ${native.length} items for ${corpus.length}`);
const mismatches = [];
corpus.forEach((input, i) => { const w = wasm(input); if (w !== native[i]) mismatches.push({ input, wasm: w, native: native[i] }); });
const summary = { corpus: corpus.length, identical: corpus.length - mismatches.length, mismatches };
if (report) writeFileSync(report, JSON.stringify(summary, null, 2));
console.log(`normalizer parity: ${summary.identical}/${summary.corpus} identical`);
for (const m of mismatches.slice(0, 20)) console.log(JSON.stringify(m));
if (mismatches.length) process.exit(1);
