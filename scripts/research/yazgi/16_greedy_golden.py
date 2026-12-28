"""Açgözlü (gürültüsüz) üretimin altın çıktısı: kareler + tam kodek çözümü. Swift YazgiSynthesizer bununla karşılaştırılır.
Kullanım: YAZGI_WORK=... python 16_greedy_golden.py <onnx_int8_dizini> <çıktı.json>"""
import sys, json, numpy as np
from ort_tts import OrtYazgi, chunks, normalize, encode
d, out = sys.argv[1], sys.argv[2]
tts = OrtYazgi(d, threads=2)
cases = []
for text, voice in [("Merhaba, bugün hava çok güzel.", "male-01"), ("Saat 14:30'da 3 kişi geldi. Sonra gittiler!", "female-02")]:
    frames = []
    for ch in chunks(normalize(text)):
        frames.append(tts.gen_chunk(encode(ch), voice, None, greedy=True).tolist())
    audio = tts.say(text, voice, greedy=True)
    cases.append({"text": text, "voice": voice, "frames": frames, "samples": len(audio), "rms": float(np.sqrt((audio.astype(np.float64) ** 2).mean())),
                  "head": audio[:4800:48].tolist()})
json.dump({"cases": cases}, open(out, "w"), ensure_ascii=False)
print([(len(f), c["samples"], c["rms"]) for c in cases for f in c["frames"]])
