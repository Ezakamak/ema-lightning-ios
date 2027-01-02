"""usage: score.py OUT label... -> UTMOS22 strong (predicted naturalness) and Whisper error rates of the rendered files. Needs torch, librosa, faster-whisper, jiwer.
Both are automatic estimates: they rank variants of one model, they do not replace listening."""
import sys, os, json, re, numpy as np, librosa, torch, jiwer
out, labels = sys.argv[1], sys.argv[2:]; torch.set_num_threads(4); src = os.environ["VOICES_SRC"]; sys.path.insert(0, src + "/src/speechmos"); from speechmos.utmos22.strong.model import UTMOS22Strong
mos = UTMOS22Strong(); mos.load_state_dict(torch.load(src + "/work/utmos.pt", map_location="cpu", weights_only=True)); mos.eval()
asr = None
if not os.environ.get("NO_ASR"): from faster_whisper import WhisperModel; asr = WhisperModel("large-v3-turbo", device="cpu", compute_type="int8", cpu_threads=4, download_root=src + "/work/whisper")
import frontends; clean = lambda s: re.sub(r"\s+", " ", re.sub(r"[^\w\s]", "", s.replace("İ", "i").replace("I", "ı").lower().replace("â", "a").replace("î", "i").replace("û", "u").replace("'", ""))).strip()
ref = [clean(x) for x in frontends.okur_letters(json.load(open(os.path.dirname(os.path.abspath(__file__)) + "/texts.json"))["quality"])]
for l in labels:
    f = sorted(x for x in os.listdir(f"{out}/{l}") if x.endswith(".wav")); m, h = [], []
    for x in f:
        a, _ = librosa.load(f"{out}/{l}/{x}", sr=16000)
        with torch.no_grad(): m.append(float(mos(torch.from_numpy(a)[None], 16000)))
        if asr: h.append(clean(frontends.okur_letters([" ".join(s.text for s in asr.transcribe(a, language="tr", beam_size=1)[0])])[0]))
    r = dict(utmos=float(np.mean(m)), each=m); r.update(dict(wer=jiwer.wer(ref, h), cer=jiwer.cer(ref, h), heard=h) if asr else {}); json.dump(r, open(f"{out}/{l}/score.json", "w"), ensure_ascii=False, indent=1)
    print(l, "UTMOS %.3f" % r["utmos"], "WER %.3f CER %.3f" % (r["wer"], r["cer"]) if asr else "", flush=True)
