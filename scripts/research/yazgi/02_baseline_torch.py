"""PyTorch CPU referansı: metin -> wav, süre / RTF / tepe RSS. Aynı kod yolu (model.generate + codec.decode)."""
import sys, time, json, numpy as np, torch, soundfile as sf
from common import *
torch.set_num_threads(int(os.environ.get("THREADS", 4)))
from yazgi_tts.api import YazgiTTS
from yazgi_tts.synth import say
t0 = time.time(); tts = YazgiTTS(HF, device="cpu"); load_s = time.time()-t0
print("yükleme %.2fs  RSS %.0f MB" % (load_s, cur_rss_mb()))
texts = json.load(open(Path(__file__).parent/"texts.json"))
res = {}
for key, text in texts.items():
    torch.manual_seed(0)
    t0 = time.time(); a = tts.say(text, voice="male-01", seed=0); dt = time.time()-t0
    sf.write(OUT/f"torch_{key}.wav", a, 24000)
    res[key] = dict(sec=dt, audio_sec=len(a)/24000, rtf=dt/(len(a)/24000))
    print(key, res[key], "tepe RSS %.0f MB" % peak_rss_mb())
res["load_s"]=load_s; res["peak_rss_mb"]=peak_rss_mb()
json.dump(res, open(OUT/"baseline_torch.json","w"), indent=1)
