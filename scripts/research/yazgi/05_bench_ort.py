"""Bir ONNX paketi dizinini ölç: yükleme, üretim süresi, RTF, süreç tepe RSS (kendi sürecinde çalıştırın). 
Kullanım: 05_bench_ort.py <paket_dizini> <etiket> [iş_parçacığı] [codec_dizini]"""
import sys, json, time, numpy as np, soundfile as sf
from common import *
from ort_tts import *
d, label = sys.argv[1], sys.argv[2]; thr = int(sys.argv[3]) if len(sys.argv) > 3 else 4
texts = json.load(open(Path(__file__).parent / "texts.json"))
t0 = time.time(); m = OrtYazgi(d, threads=thr); load = time.time() - t0
rss_load = cur_rss_mb(); res = {"label": label, "load_s": load, "rss_after_load_mb": rss_load, "threads": thr}
m.say("ısınma cümlesi.", seed=0)  # ilk çalıştırma ısınması
for key, text in texts.items():
    for mode in ("greedy", "sampled"):
        m.timing = {"talker": 0.0, "tail": 0.0, "codec": 0.0, "frames": 0}
        t0 = time.time(); a = m.say(text, seed=0, greedy=(mode == "greedy")); dt = time.time() - t0
        sf.write(OUT / f"{label}_{key}_{mode}.wav", a, 24000)
        res[f"{key}_{mode}"] = dict(sec=dt, audio_sec=len(a) / 24000, rtf=dt / (len(a) / 24000), **{k: round(v, 3) for k, v in m.timing.items()})
res["peak_rss_mb"] = peak_rss_mb(); res["size_mb"] = sum(sizeof_mb(Path(d) / f) for f in ["prefix_embed.onnx","talker.onnx","tail.onnx","codec_decoder.onnx"] if (Path(d)/f).exists())
json.dump(res, open(OUT / f"bench_{label}.json", "w"), indent=1)
print(json.dumps(res, indent=1))
