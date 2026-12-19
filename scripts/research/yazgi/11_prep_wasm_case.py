"""Node/ORT-web testi için: metin kimlikleri + ORT-python açgözlü referans kodları (aynı paketle) -> case.json"""
import json, numpy as np, sys
from common import *
from ort_tts import *
pkg = sys.argv[1]
m = OrtYazgi(pkg, threads=4)
cases = []
TEXTS = json.load(open(Path(__file__).parent / "eval_texts.json")) if len(sys.argv) > 2 and sys.argv[2] == "eval" else ["Merhaba, bugün hava çok güzel.", "Bugün İstanbul'da hava parçalı bulutlu, sıcaklık 18 derece civarında. Akşam saatlerinde rüzgâr hızlanacak."]
for t in TEXTS:
    ids = encode(normalize(t)); codes = m.gen_chunk(ids, "male-01", None, greedy=True) if len(TEXTS) < 5 else np.zeros((0, 16), np.int64)
    cases.append({"text": t, "ids": ids, "ref_codes": codes.tolist()})
json.dump({"voice": "male-01", "cases": cases}, open(OUT / ("wasm_case_eval.json" if len(TEXTS) > 4 else "wasm_case.json"), "w"))
print([len(c["ref_codes"]) for c in cases], "kare")
