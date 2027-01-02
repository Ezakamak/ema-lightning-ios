"""What the publishers' Python front ends say about every test sentence: the reference of FiveVoicesFrontEndTests.
usage: make_golden.py out.json.gz [texts.json ...]   default texts: tests/fixtures/alt-voice-text-parity.json and texts.json"""
import gzip, json, sys
import frontends as f
out, *more = sys.argv[1:]; texts = []
for p in more or [f.ROOT + "/tests/fixtures/alt-voice-text-parity.json", f.HERE + "/texts.json"]:
    d = json.load(open(p)); texts += d if isinstance(d, list) else [c["text"] for c in d["cases"]] if "cases" in d else [t for v in d.values() for t in v]
texts = list(dict.fromkeys(t for t in texts if t.strip() and "\x00" not in t)); g = {"texts": texts}
def safe(fn, t):
    try: return fn(t)
    except Exception as e: return None                     # the original raises here; the port only has to survive
a = f.ahenk_front(); vocab = json.load(open(f.SRC + "/m/ahenk/onnx/ahenk-cep.json"))["vocab"]; letters = frozenset(vocab); g["ahenk"] = [safe(lambda t: a.frontend(a.normalize(t), letters), t) for t in texts]
g["okur"] = f.okur_letters(texts)
s = f.seda_tts(); from normalizer_tr import Normalizer; from tokenizers import Tokenizer; n = Normalizer(); c = json.load(open(f.SRC + "/m/seda/config.json")); sym = set(c["symbols"]); tok = Tokenizer.from_file(f.SRC + "/m/seda/tokenizer.json"); tok.enable_truncation(256)
def spoken(t):
    try: return n.normalize(" ".join(t.split()), ambiguity_policy="fallback").normalized_text
    except Exception: return " ".join(t.split())
g["seda_spoken"] = [spoken(t) for t in texts]; g["seda"] = [[s.normalize(p, sym) for p in s.split_sentences(t)] for t in g["seda_spoken"]]
g["seda_ids"] = [[tok.encode(p).ids for p in ps] for ps in g["seda"]]
ns, _ = f.neo_space(); import re; ns["_EMO9"] = []; ns["_LAUGH9"] = re.compile(r"(?!)")      # recorded laughs and sighs are not part of the app
g["neo"] = []; g["neo_read"] = []
for t in texts:
    r, k = [], []; t = t.replace("[", "(").replace("]", ")")                # the original takes text in brackets for a sound and drops it
    for par in [p for p in ns["re"].split(r"\n\s*\n", ns["_ud"].normalize("NFC", t)) if p.strip()]:
        for x in ns["split_sents8"](par.replace("\n", " ")):
            x = ns["front9"](x, ns["VOCAB"], {}); x = " ".join(p if p.startswith("[") else ns["front14"](p, False) for p in ns["re"].split(r"(\[[^\[\]]+\])", x) if p.strip()); r.append(x); k.append(safe(lambda y: " ".join(ns["text_toks8"](y, ns["VOCAB"])), x))
    g["neo_read"].append(r); g["neo"].append(k)
open(out, "wb").write(gzip.compress(json.dumps(g, ensure_ascii=False, separators=(",", ":")).encode(), 9, mtime=0)); print(len(texts), {k: v[1] for k, v in g.items()}); print("original fails:", {k: sum(x is None or (isinstance(x, list) and None in x) for x in g[k]) for k in ("ahenk", "neo")})
