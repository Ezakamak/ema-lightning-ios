"""ONNX fp32 <-> PyTorch eşdeğerlik: (a) kodek çözücü dalga formu, (b) konuşmacı+tahminci açgözlü kodlar, (c) aynı gürültüyle örneklenmiş kare."""
import numpy as np, torch, onnxruntime as ort, sys
from common import *
from modules import *
from ort_tts import *
model, codec, _, _ = load_torch()
D = OUT / "onnx_fp32"
# sessizlik karesi (özgün synth.silence ile aynı) — kodlayıcı yalnız burada, bir kez kullanılır
with torch.no_grad():
    sil = codec.encode(torch.zeros(1, 24000))[0].T[6].numpy().astype(np.int64)
np.save(D / "silence_frame.npy", sil); print("silence frame", sil.tolist())
m = OrtYazgi(D)
# (a) kodek
torch.manual_seed(1)
for T in (7, 50, 163):
    codes = torch.randint(0, 2048, (1, 16, T))
    with torch.no_grad(): ref = codec.decode(codes)[0].numpy()
    got = m.cd.run(None, {"codes": codes.numpy()})[0][0]
    err = np.abs(ref - got).max(); print(f"codec T={T}: max|Δ|={err:.2e}  ref rms={np.sqrt((ref**2).mean()):.3f}  uzunluk {len(ref)}/{len(got)}")
# (b) açgözlü üretim: özgün TTS.generate (temperature=0) vs ORT
codes_v, spk = load_voice("male-01")
text = "Merhaba, bugün hava çok güzel."; ids = encode(normalize(text))
with torch.no_grad():
    ref = model.generate(ids, codes_v, max_frames=60, temperature=0, pred_temperature=0, spk=spk).numpy()
got = m.gen_chunk(ids, "male-01", None, greedy=True, max_frames=60)
n = min(len(ref), len(got)); same = (ref[:n] == got[:n]).all(1)
print(f"açgözlü: PyTorch {len(ref)} kare, ORT {len(got)} kare; ilk {n} karede birebir eşit kare oranı = {same.mean():.3f}; ilk farklı kare = {int(np.argmin(same)) if not same.all() else None}")
# (c) aynı gürültü: Tail PyTorch modülü vs ONNX
tl = Tail(model); rng = np.random.default_rng(3); bad = 0
for i in range(20):
    h = torch.randn(1, 512) * 1.5
    nf, nr = gumbel(rng, (1, 2049)), gumbel(rng, (15, 2048))
    with torch.no_grad(): fr, eos, nx = tl(h, torch.from_numpy(nf), torch.from_numpy(nr), torch.tensor(1/0.8), torch.tensor(1/0.3))
    o = m.tl.run(None, {"h": h.numpy(), "noise_first": nf, "noise_rest": nr, "inv_t": np.array(1/0.8, np.float32), "inv_tp": np.array(1/0.3, np.float32)})
    bad += int((fr.numpy() != o[0]).sum()); 
print("Tail (rastgele h, aynı gürültü, 20 kare x 16 kod): farklı kod sayısı =", bad)
