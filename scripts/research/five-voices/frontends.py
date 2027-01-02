"""Builds the five voices with the publishers' own text front ends. SRC is the folder with the pinned downloads and clones (README.md)."""
import json, os, subprocess, sys, types, importlib.util
import pipes
SRC = os.environ["VOICES_SRC"]; HERE = os.path.dirname(os.path.abspath(__file__)); ROOT = os.path.abspath(HERE + "/../../..")

def okur_letters(texts):
    lines = "".join(json.dumps(t) + "\n" for t in texts)
    out = subprocess.run([f"{SRC}/src/okur-tts/frontend-rs/target/release/okur-frontend"], input=lines, capture_output=True, text=True, check=True).stdout
    return [json.loads(l) for l in out.splitlines()]
def enpe_sentences(text):
    js = f"import {{splitSentences, spellOutTr, autoPunctuateTr, normalizeTr}} from '{ROOT}/App/Resources/EMA/alt/enpe-engine.js'; console.log(JSON.stringify(splitSentences(autoPunctuateTr(spellOutTr(process.argv[1]))).map(normalizeTr)))"
    return json.loads(subprocess.run(["node", "--input-type=module", "-e", js, "--", text], capture_output=True, text=True, check=True).stdout)
def ahenk_front():
    sys.path.insert(0, f"{SRC}/src/ahenk-turkish-tts/src"); sys.path.insert(0, f"{SRC}/src/ahenk-turkish-tts/site/py"); import ahenk_front; return ahenk_front
def seda_tts():
    s = importlib.util.spec_from_file_location("seda_tts", f"{SRC}/src/whl/sedalib-1.5.0-py3-none-any/sedalib/tts.py"); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); return m
def neo_space(torch_too=False):
    d = f"{SRC}/m/neo"; sys.path.insert(0, d); import neo_axion_nano as n; c = json.load(open(d + "/config.json")); n._g2p_kur(d + "/kaynak", c)
    if torch_too: return n.NeoAxionNano(d)
    g = {"__name__": "neo"}; exec(open(d + "/kaynak/nano_onuc.py").read(), g); g["VOCAB"] = json.load(open(d + "/kaynak/vocab_v3.json")); return g, c

def make(name, directory=None, threads=1, **kw):
    d = directory or {"okur": f"{SRC}/m/okur/onnx", "ahenk": f"{SRC}/m/ahenk/onnx", "seda": f"{SRC}/m/seda", "neo": f"{SRC}/work/neo/fp32", "studio": f"{SRC}/m/enpe/onnx_studio", "turbo": f"{SRC}/m/enpe/onnx_turbo_6adim"}[name]
    if name == "okur": return pipes.Okur(d, lambda t: okur_letters([t])[0], threads, **kw)
    if name == "ahenk": return pipes.Ahenk(d, ahenk_front().prepare, threads, **kw)
    if name == "seda": return pipes.Seda(d, seda_tts(), threads, **kw)
    if name == "neo": g, c = neo_space(); return pipes.Neo(d, g, c, threads, **kw)
    return pipes.Enpe(d, enpe_sentences, threads, **kw)
