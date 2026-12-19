"""PyTorch -> ONNX (parça parça) + PyTorch ile sayısal eşdeğerlik testi. Çıktı: $YAZGI_WORK/out/onnx_fp32/"""
import json, numpy as np, torch
from common import *
from modules import *
torch.manual_seed(0)
model, codec, _, _ = load_torch()
D = OUT / "onnx_fp32"; D.mkdir(exist_ok=True)
OPSET = 17
pe, tk, tl, cd = PrefixEmbed(model), Talker(model), Tail(model), CodecDecoder(codec)

def export(mod, args, name, inn, outn, dyn):
    torch.onnx.export(mod, args, str(D / name), input_names=inn, output_names=outn, dynamic_axes=dyn,
                      opset_version=OPSET, dynamo=False, do_constant_folding=True)
    print("yazıldı", name, "%.1f MB" % sizeof_mb(D / name))

codes, spk = load_voice("male-01")
with torch.no_grad():
    vt = (model.voice(codes[None], torch.ones(1, codes.shape[0], dtype=torch.bool)) + model.spk(spk[None]).view(1, 4, 512))
    ids = torch.randint(2, 40, (1, 30))
    export(pe, (vt, ids), "prefix_embed.onnx", ["voice_tokens", "text_ids"], ["x"], {"text_ids": {1: "L"}, "x": {1: "n"}})
    x = pe(vt, ids)
    pk = torch.zeros(12, 1, 8, 0, 64); pv = torch.zeros_like(pk)
    export(tk, (x, pk, pv), "talker.onnx", ["x", "past_k", "past_v"], ["h", "present_k", "present_v"],
           {"x": {1: "t"}, "past_k": {3: "P"}, "past_v": {3: "P"}, "present_k": {3: "PT"}, "present_v": {3: "PT"}})
    h = torch.randn(1, 512)
    nf, nr = torch.zeros(1, 2049), torch.zeros(15, 2048)
    export(tl, (h, nf, nr, torch.tensor(1.0), torch.tensor(1.0)), "tail.onnx",
           ["h", "noise_first", "noise_rest", "inv_t", "inv_tp"], ["frame", "eos", "next_x"], {})
    c = torch.randint(0, 2048, (1, 16, 50))
    export(cd, (c,), "codec_decoder.onnx", ["codes"], ["audio"], {"codes": {2: "T"}, "audio": {1: "S"}})
# ses tokenları (8 ses)
vt_all = {}
for v in json.load(open(HF / "config.json"))["voices"]:
    codes, spk = load_voice(v)
    with torch.no_grad():
        vt_all[v] = (model.voice(codes[None], torch.ones(1, codes.shape[0], dtype=torch.bool)) + model.spk(spk[None]).view(1, 4, 512))[0].numpy()
np.savez(D / "voice_tokens.npz", **vt_all)
print("voice_tokens.npz %.0f KB" % (sizeof_mb(D / "voice_tokens.npz") * 1000))
json.dump({k: list(map(float, v.ravel()[:0])) for k, v in vt_all.items()}, open(D/"_voices_index.json","w"))
