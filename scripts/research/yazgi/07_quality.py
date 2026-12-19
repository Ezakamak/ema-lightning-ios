"""Kalite karşılaştırması (ölçülebilir olanlar): (1) öğretmen zorlamalı kare uyumu (nicemlenmiş konuşmacı/tahminci vs fp32),
(2) kodek nicemleme hatası (aynı kodlar -> dalga biçimi SNR + log-mel L1), (3) Whisper ile yaklaşık WER (ASR zayıf olduğundan YALNIZ göreli).
NOT: dinleme kalitesi (doğallık/UTMOS) ölçülmedi."""
import sys, json, re, numpy as np, soundfile as sf, librosa, jiwer, torch
from common import *
from ort_tts import *
texts = json.load(open(Path(__file__).parent / "eval_texts.json"))
variants = sys.argv[1].split(","); asr_name = sys.argv[2] if len(sys.argv) > 2 else "openai/whisper-tiny"
ref_m = OrtYazgi(OUT / "onnx_fp32", threads=4)
def logmel(a): return np.log(librosa.feature.melspectrogram(y=a, sr=24000, n_fft=1024, hop_length=240, n_mels=80) + 1e-5)
# ---- (1)(2)
rows = {}
for v in ([] if os.environ.get("SKIP_TF") else variants):
    if v == "onnx_fp32": continue
    q = OrtYazgi(OUT / v, threads=4); agree1, agree16, snr, mel = [], [], [], []
    for t in texts[:4]:
        ids = encode(normalize(t)); 
        x = ref_m.pe.run(None, {"voice_tokens": ref_m.voices["male-01"][None], "text_ids": np.array([ids], np.int64)})[0]
        pk = np.zeros((12,1,8,0,64), np.float32); pv = pk.copy(); xq = x.copy(); pkq, pvq = pk.copy(), pv.copy()
        one, zr, nf, nr = np.array(1, np.float32), None, np.zeros((1,2049),np.float32), np.zeros((15,2048),np.float32)
        frames = []
        for _ in range(60):
            h, pk, pv = ref_m.tk.run(None, {"x": x, "past_k": pk, "past_v": pv})
            fr, eos, xn = ref_m.tl.run(None, {"h": h, "noise_first": nf, "noise_rest": nr, "inv_t": one, "inv_tp": one})
            hq, pkq, pvq = q.tk.run(None, {"x": x, "past_k": pkq, "past_v": pvq})      # AYNI girdi (öğretmen zorlamalı)
            frq = q.tl.run(None, {"h": hq, "noise_first": nf, "noise_rest": nr, "inv_t": one, "inv_tp": one})[0]
            if eos[0]: break
            agree1.append(fr[0,0] == frq[0,0]); agree16.append((fr[0] == frq[0]).mean()); frames.append(fr[0]); x = xn
        codes = np.array(frames)
        a0 = ref_m.decode(codes); a1 = q.decode(codes)
        snr.append(10*np.log10((a0**2).sum() / (((a0-a1)**2).sum() + 1e-12))); mel.append(np.abs(logmel(a0)-logmel(a1)).mean())
    rows[v] = dict(first_code_agree=float(np.mean(agree1)), all16_agree=float(np.mean(agree16)), codec_snr_db=float(np.mean(snr)), codec_logmel_L1=float(np.mean(mel)))
    print(v, rows[v], flush=True)
if rows: json.dump(rows, open(OUT / "quality_teacher_forced.json", "w"), indent=1)
# ---- (3) ASR
from transformers import pipeline
asr = pipeline("automatic-speech-recognition", model=asr_name, device=-1)
def norm(s): return re.sub(r"\s+", " ", re.sub(r"[^\w\s]", "", s.replace("İ","i").replace("I","ı").lower())).strip()
def wer_for(gen):
    refs, hyps = [], []
    for t in texts:
        for seed in (0, 1):
            a = gen(t, seed); a16 = librosa.resample(a.astype(np.float32), orig_sr=24000, target_sr=16000)
            hyp = asr({"raw": a16, "sampling_rate": 16000}, generate_kwargs={"language": "turkish", "task": "transcribe"})["text"]
            spoken = normalize(t)   # referans: sayılar/tarihler okunmuş hâl (ön uç çıktısı)
            refs.append(norm(spoken)); hyps.append(norm(hyp))
    return jiwer.wer(refs, hyps), jiwer.cer(refs, hyps)
out = {}
for v in variants:
    m = ref_m if v == "onnx_fp32" else OrtYazgi(OUT / v, threads=4)
    out[v] = wer_for(lambda t, s: m.say(t, seed=s)); print("ASR", asr_name, v, "WER %.3f CER %.3f" % out[v], flush=True)
# PyTorch referansı
from yazgi_tts.api import YazgiTTS
tts = YazgiTTS(HF, device="cpu"); out["torch_fp32"] = wer_for(lambda t, s: tts.say(t, voice="male-01", seed=s)); print("ASR", asr_name, "torch_fp32 WER %.3f CER %.3f" % out["torch_fp32"])
json.dump({"asr": asr_name, "n_utterances": len(texts) * 2, "wer_cer": out}, open(OUT / f"asr_{asr_name.split('/')[-1]}.json", "w"), indent=1)
