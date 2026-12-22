// Preserve the previously shipped, approved baseline; this does not approve new candidates.
import {readFileSync,writeFileSync} from 'node:fs';
import {checksum} from '../cloudflare/pronunciation-api/src/dictionary.js';
// Baseline = the published v1 list plus the owner-requested corrections of RAM and PostgreSQL (2026-12-22).
const rules=JSON.parse(readFileSync(new URL('../App/Resources/EMA/pronunciations.json',import.meta.url)));
if(rules.length!==158 || await checksum(rules)!=='7dc93cd21b4554957679c1c4afbf6d5513083afb428ca0122a55223fea67a9c9') throw Error('Baseline changed; requires review');
writeFileSync(process.argv[2]||'build/reviewed-seed.json',JSON.stringify(rules.map(r=>({...r,status:'verified',confidence:1,reviewedBy:'legacy-shipped-baseline',provenance:'EMA bundled 158 rules; not a new auditory review'})),null,2)+'\n');
