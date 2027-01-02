"""Audio of the reference pipelines (pipes.py with the publishers' front ends) for FiveVoicesTests: every 97th sample at 48 kHz.
usage: make_audio_golden.py <folder with the packs> <out.json.gz>"""
import gzip, json, sys, numpy as np
import frontends, pipes
packs, out = sys.argv[1:]; rows = []
T = ["Merhaba, bugün hava çok güzel.", "Siparişiniz 14 Ekim'de saat 15:30'da kargoya verildi. Toplam 1.299,90 TL.", "Dr. Ayşe Yılmaz şoföre sordu: Neden geç kaldın?"]
cases = [("okur", T[0], "", 1, 0), ("okur", T[1], "", 1.25, 3), ("ahenk", T[0], "neutral", 1, 0), ("ahenk", T[2], "sad", .8, 5), ("seda", T[0], "", 1, 0), ("seda", T[2], "normal/angry", 1, 7), ("seda", T[0], "whisper/sad", .8, 1),
         ("neo", T[0], "normal", 1, 0), ("neo", T[1], "neşeli", 1, 2), ("neo", T[2], "enerjik", 1.3, 4)]
voices = {}
for name, text, style, speed, seed in cases:
    v = voices.setdefault(name, frontends.make(name, f"{packs}/{name}", **{"ahenk": {"variant": "fp32"}, "okur": {"files": {g: g + ".onnx" for g in ("text", "sample", "decoder")}}}.get(name, {}))); kw = dict(speed=speed, seed=seed)
    if name == "seda": s, _, e = style.partition("/"); kw.update(style=s or "normal", emotion=e or None)
    elif style: kw.update(style=style)
    parts = [a for _, a in v.pieces(text, **kw)]
    if name == "seda": parts = [np.concatenate([np.zeros(0) if k == 0 else np.zeros(5760), pipes.resample(a if k == 0 else a[round(.12 * 22050):], 22050)]) for k, a in enumerate(parts)]
    if name == "neo":
        g, parts = {"normal": 1.0, "neşeli": .9, "enerjik": .92}[style], parts; fixed = []
        for k, a in enumerate(parts): n = len(a) - (7200 if k < len(parts) - 1 else 0); top = np.abs(a).max() * g; fixed.append(np.concatenate([pipes.upsample2x(a[:n] * (g * 10 ** -.05 / top if top > 10 ** -.05 else g)), np.zeros(2 * (len(a) - n))]))
        parts = fixed
    a = np.concatenate(parts); rows.append(dict(voice=name, text=text, style=style, speed=speed, seed=seed, samples=len(a), every=97, audio=[round(float(x) * 32768) for x in a[::97]])); print(name, style, len(a) / 48000, float(np.sqrt((a ** 2).mean())))
open(out, "wb").write(gzip.compress(json.dumps(dict(cases=rows), ensure_ascii=False, separators=(",", ":")).encode(), 9, mtime=0))
