"""Exports Neo Axion Nano (PyTorch, northeasterlyone/neo-axion-nano 5142c417) as two ONNX graphs.
usage: export_neo.py <model folder> <out folder>. torch 2.16.0, onnxscript 0.7.2; the same input gives the same bytes."""
import sys, json, os, numpy as np, torch, torch.nn as nn, torch.nn.functional as F
repo, out = sys.argv[1], sys.argv[2]
sys.path.insert(0, repo)
from neo_axion_nano import NeoAxionNano
tts = NeoAxionNano(repo); net = tts.net; c = net.c
class Front(nn.Module):
    """ids, style, noise (already scaled by the temperatures) -> phoneme states, prosody in physical units."""
    def __init__(s, net, steps): super().__init__(); s.enc, s.pro = net.enc, net.pro; s.n = steps; s.register_buffer("mu", net.p_mu.clone()); s.register_buffer("sd", net.p_sd.clone())
    def forward(s, ids, style, noise):
        T = ids.shape[1]; e = s.enc
        x = (e.emb(ids) + e.stil(style)[:, None]).transpose(1, 2)
        for b in e.conv: x = b(x)
        p = torch.arange(T, dtype=torch.float32)[:, None]; i = torch.arange(c["D"] // 2, dtype=torch.float32)[None]
        a = p / (10000 ** (2 * i / c["D"])); x = x.transpose(1, 2) + torch.cat([a.sin(), a.cos()], -1)[None]
        for l in e.att:
            q = l.qkv(l.ln1(x)).view(1, T, 3, l.h, c["D"] // l.h).permute(2, 0, 3, 1, 4)
            w = torch.softmax(q[0] @ q[1].transpose(-1, -2) / (c["D"] // l.h) ** 0.5, -1) @ q[2]
            x = x + l.o(w.transpose(1, 2).reshape(1, T, c["D"])); x = x + l.f2(F.gelu(l.f1(l.ln2(x))))
        h = e.ln(x); y = noise
        for k in range(s.n):
            z = s.pro.gir(torch.cat([y, h], -1)) + s.pro.t(torch.full((1,), k / s.n))[:, None]; z = z.transpose(1, 2)
            for b in s.pro.blok: z = b(z)
            y = y + s.pro.cik(z.transpose(1, 2)) / s.n
        return h, y * s.sd + s.mu
class Back(nn.Module):
    """Phoneme states spread over frames by `index`, frame prosody -> spectrum (magnitude, cosine, sine)."""
    def __init__(s, net): super().__init__(); s.dec, s.voc = net.dec, net.voc
    def forward(s, h, index, prosody, style):
        d, v = s.dec, s.voc
        z = (d.gir(torch.cat([h[:, index], prosody], -1)) + d.stil(style)[:, None]).transpose(1, 2)
        for b in d.blok: z = b(z)
        o = d.cik(d.ln(z.transpose(1, 2)))
        lf0 = prosody[..., 0] + o[..., -2]; vo = (torch.sigmoid(o[..., -1]) > 0.5).float()
        x = torch.cat([o[..., :-2], (lf0 * vo)[..., None], vo[..., None]], -1).transpose(1, 2)
        z = v.ln0(v.gir(x).transpose(1, 2)).transpose(1, 2)
        for b in v.blok: z = b(z)
        o = v.cik(v.ln(z.transpose(1, 2))).transpose(1, 2); K = v.nfft // 2 + 1
        return torch.exp(o[:, :K].clamp(max=10.0)), torch.cos(o[:, K:]), torch.sin(o[:, K:])
os.makedirs(out, exist_ok=True)
T, S = 23, 90
f, b = Front(net, tts.config["ayar"]["ADIM"]).eval(), Back(net).eval()
sh, fr = torch.export.Dim("phonemes", min=3, max=2000), torch.export.Dim("frames", min=3, max=12000)
with torch.no_grad():
    torch.onnx.export(f, (torch.randint(4, 90, (1, T)), torch.tensor([1]), torch.randn(1, T, 5)), f"{out}/front.onnx", input_names=["ids", "style", "noise"], output_names=["h", "prosody"],
        dynamic_shapes=({1: sh}, None, {1: sh}), opset_version=18, dynamo=True, external_data=False)
    torch.onnx.export(b, (torch.randn(1, T, c["D"]), torch.randint(0, T, (S,)).sort()[0], torch.randn(1, S, 4), torch.tensor([1])), f"{out}/back.onnx", input_names=["h", "index", "prosody", "style"], output_names=["mag", "cos", "sin"],
        dynamic_shapes=({1: sh}, {0: fr}, {1: fr}, None), opset_version=18, dynamo=True, external_data=False)
print({n: os.path.getsize(f"{out}/{n}") for n in os.listdir(out)})
