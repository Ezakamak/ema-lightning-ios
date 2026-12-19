"""Ağırlık dosyalarının içeriği: parametre sayıları, dtype, parça bazında boyut."""
import torch, numpy as np
from common import *
model, codec, st, st2 = load_torch()
def n(m): return sum(p.numel() for p in m.parameters())
print("model.pt anahtarları:", list(st.keys()), "config:", st["config"])
print("codec.pt anahtarları:", list(st2.keys()))
print("TTS toplam param: %.2f M" % (n(model)/1e6))
for name, m in [("talker", model.talker), ("predictor", model.predictor), ("voice enc", model.voice), ("text emb", model.text), ("frame digit emb", model.frame), ("first head", model.first), ("handoff", model.handoff), ("pred_embed", model.pred_embed), ("heads x15", model.heads), ("spk", model.spk)]:
    print("  %-16s %.2f M" % (name, n(m)/1e6))
print("dtype:", {str(p.dtype) for p in model.parameters()})
print("Codec: encoder %.1f M | quantizer %.1f M | decoder %.1f M" % (n(codec.encoder)/1e6, n(codec.quantizer)/1e6, n(codec.decoder)/1e6))
for v in ["male-01","female-01"]:
    z = np.load(HF/"voices"/f"{v}.npz"); print(v, {k:(z[k].shape,z[k].dtype) for k in z.files})
