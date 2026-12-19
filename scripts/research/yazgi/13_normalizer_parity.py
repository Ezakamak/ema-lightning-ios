"""Yazgı'nın ön ucu normalizer-tr 0.7.0 (Python, ambiguity_policy='preserve') kullanır; uygulamada normalizer.wasm (d0bc1bc) var.
Aynı korpusu iki yoldan geçirip eşitliği ölçer. Kullanım: 13_normalizer_parity.py <corpus.txt> <wasm_out.json>"""
import sys, json
from normalizer_tr import Normalizer
n = Normalizer(); corpus = [l for l in open(sys.argv[1], encoding="utf8").read().split("\n") if l]
res = []
for t in corpus:
    try: res.append(n.normalize(t, ambiguity_policy="preserve").normalized_text)
    except Exception as e: res.append("<<ERR %s>>" % type(e).__name__)
json.dump({"corpus": corpus, "py": res}, open(sys.argv[2], "w"), ensure_ascii=False)
