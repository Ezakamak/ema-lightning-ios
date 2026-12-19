// 13_normalizer_parity.py çıktısını uygulamanın normalizer.wasm'ı ile karşılaştırır. Kullanım: node 13_normalizer_parity.mjs <norm_py.json> <repo_kökü>
import { readFileSync } from 'node:fs'; import { pathToFileURL } from 'node:url';
const [pyJson, repo] = process.argv.slice(2);
const { fromInstance } = await import(pathToFileURL(repo + '/App/Resources/EMA/normalizer.js').href);
const { instance } = await WebAssembly.instantiate(readFileSync(repo + '/App/Resources/EMA/models/normalizer.wasm'), {});
const w = fromInstance(instance); const { corpus, py } = JSON.parse(readFileSync(pyJson, 'utf8'));
const diff = corpus.map((t, i) => [t, py[i], w(t)]).filter(([, a, b]) => a !== b);
console.log(`python(0.7.0, preserve) vs app normalizer.wasm: ${corpus.length - diff.length}/${corpus.length} aynı`);
for (const d of diff.slice(0, 8)) console.log(JSON.stringify(d));
