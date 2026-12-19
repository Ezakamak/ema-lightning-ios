"""ORT-web (Node/WASM) çıktılarını Whisper ile yaklaşık WER'e çevirir. Kullanım: 12_asr_wasm.py <wasm_out_dizini> <model>"""
import sys, re, json, numpy as np, librosa, jiwer
from common import *
import types
from yazgi_tts.frontend import normalize
from transformers import pipeline
d = Path(sys.argv[1]); name = sys.argv[2] if len(sys.argv) > 2 else "openai/whisper-tiny"
texts = json.load(open(Path(__file__).parent / "eval_texts.json"))
asr = pipeline("automatic-speech-recognition", model=name, device=-1)
def norm(s): return re.sub(r"\s+", " ", re.sub(r"[^\w\s]", "", s.replace("İ","i").replace("I","ı").lower())).strip()
refs, hyps = [], []
for i, t in enumerate(texts):
    a = np.fromfile(d / f"wasm_{i}.f32", dtype="<f4"); a16 = librosa.resample(a, orig_sr=24000, target_sr=16000)
    h = asr({"raw": a16, "sampling_rate": 16000}, generate_kwargs={"language": "turkish", "task": "transcribe"})["text"]
    refs.append(norm(normalize(t))); hyps.append(norm(h))
print(name, d.name, "WER %.3f CER %.3f (n=%d)" % (jiwer.wer(refs, hyps), jiwer.cer(refs, hyps), len(refs)))
