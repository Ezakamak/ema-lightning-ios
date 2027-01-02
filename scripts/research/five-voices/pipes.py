"""Reference pipelines of the five voices around their ONNX graphs, in the steps the Swift engines take. Needs numpy and onnxruntime; the
text front ends are the publishers' own Python, taken from the pinned downloads (see README.md). Nothing here runs in the app."""
import json, math, os, sys, time
import numpy as np, onnxruntime as ort

def session(path, threads=1):
    o = ort.SessionOptions(); o.intra_op_num_threads = threads; o.inter_op_num_threads = 1
    o.add_session_config_entry("session.intra_op.allow_spinning", "0"); o.log_severity_level = 3
    return ort.InferenceSession(str(path), o, providers=["CPUExecutionProvider"])

class Mulberry:
    """EnpeDSP.Mulberry32 with EnpeDSP.gaussian: mulberry32 and Box-Muller, one stream for a whole request."""
    def __init__(self, seed): self.s = seed & 0xFFFFFFFF
    def u(self):
        self.s = (self.s + 0x6D2B79F5) & 0xFFFFFFFF; z = self.s
        z = ((z ^ (z >> 15)) * (z | 1)) & 0xFFFFFFFF; z ^= (z + (((z ^ (z >> 7)) * (z | 61)) & 0xFFFFFFFF)) & 0xFFFFFFFF
        return ((z ^ (z >> 14)) & 0xFFFFFFFF) / 4294967296.0
    def gauss(self, count, scale=1.0, okur=False):
        out = np.empty(count, np.float32)
        for i in range(0, count, 2):
            v = self.u(); r = math.sqrt(-2 * math.log(1 - v if okur else max(1e-7, v))) * scale; a = 2 * math.pi * self.u(); out[i] = r * math.cos(a)
            if i + 1 < count: out[i + 1] = r * math.sin(a)
        return out

def upsample2x(x):
    """EnpeDSP.upsample2x"""
    k = np.arange(48) - 23.5; t = np.sinc(k) * .5 * (1 + np.cos(np.pi * k / 24)); t /= t.sum(); y = np.empty(2 * len(x)); y[::2] = x; y[1::2] = np.convolve(np.pad(x, (23, 24)), t[::-1], "valid"); return y

def resample(x, rate, out=48000):
    """OutputResampler: 24 taps of a Kaiser-windowed sinc."""
    step, cut = rate / out, min(1, out / rate) * .97; n = round(len(x) / step); p = np.arange(n) * step; b = np.floor(p).astype(int); y = np.zeros(n); px = np.pad(x, 40)
    table = lambda d: np.where(np.abs(d) < 12, cut * np.sinc(cut * d) * np.i0(8 * np.sqrt(np.maximum(0, 1 - (d / 12) ** 2))) / np.i0(8.0), 0)
    for k in range(-11, 13): y += px[b + k + 40] * table(k - (p - b))
    return y

def istft(mag, cos, sin, n=1024, hop=256):
    """Vocos "center" inverse STFT, without the limiter Enpe puts behind it."""
    T = mag.shape[1]; w = 0.5 * (1 - np.cos(2 * np.pi * np.arange(n) / n)); L = n + (T - 1) * hop; y = np.zeros(L); e = np.zeros(L)
    f = np.fft.irfft(mag * (cos + 1j * sin), n, axis=0)
    for t in range(T): y[t * hop:t * hop + n] += f[:, t] * w; e[t * hop:t * hop + n] += w * w
    return y[n // 2:n // 2 + T * hop] / np.maximum(e[n // 2:n // 2 + T * hop], 1e-8)

class Voice:
    """`say` returns (audio, text the model read). `clock` has the seconds to the first and to the last audio."""
    def __init__(self, directory, threads=1, **files):
        self.d, self.clock = str(directory), (0, 0)
        for k, f in files.items(): setattr(self, k, session(os.path.join(self.d, f), threads))
    def say(self, text, **kw):
        t = time.perf_counter(); out, first = [], None; spoken = []
        for read, a in self.pieces(text, **kw):
            if first is None: first = time.perf_counter() - t
            out.append(a); spoken.append(read)
        self.clock = (first, time.perf_counter() - t)
        return np.concatenate(out).astype(np.float32), " ".join(spoken)

class Okur(Voice):
    sr = 48000
    def __init__(self, d, frontend, threads=1, files=None):
        self.c = json.load(open(f"{d}/config.json")); f = files or self.c["files"]
        super().__init__(d, threads, text=f["text"], sample=f["sample"], dec=f["decoder"]); self.front = frontend
        self.ids = {s: i for i, s in enumerate(self.c["symbols"])}
    def pieces(self, text, seed=0, speed=1.0, noise=None, **_):
        for i, p in enumerate(okur_chunk(self.front(text))): yield p, self.render(p, speed, seed + i)
    def render(self, p, speed, seed):
        ids = np.array([[self.ids.get(c, 1) for c in p]], np.int64); h, dur = self.text.run(None, {"ids": ids}); dur = (dur / speed).astype(np.float32)
        cw, ws, n = words(p); end = np.round(np.cumsum(np.bincount(cw, dur[0].astype(np.float64), n))).astype(int); cnt = np.maximum(np.diff(end, prepend=0), 0)
        fw = np.repeat(np.arange(n), cnt); fp = np.concatenate([np.arange(k) / k for k in cnt if k]).astype(np.float32); T, S, C = len(fw), len(self.c["times"]), self.c["latent_dim"]
        z = self.sample.run(None, dict(h=h, dur=dur, cw=cw[None], wstart=ws[None], fw=fw[None], fp=fp[None], noise=Mulberry(seed).gauss(S * T * C, okur=True).reshape(S, 1, T, C)))[0]
        return self.dec.run(None, {"z": z})[0][0]

def words(p):
    st = [i for i, c in enumerate(p) if c != " " and (i == 0 or p[i - 1] == " ")] or [0]; b = [0, *st[1:], len(p)]; cw, ws = [], []
    for w in range(len(b) - 1): cw += [w] * (b[w + 1] - b[w]); ws += [b[w]] * (b[w + 1] - b[w])
    return np.array(cw, np.int64), np.array(ws, np.int64), len(b) - 1

def okur_chunk(t, limit=360):
    import re
    def split(s, rx):
        out, a = [], 0
        for m in re.finditer(rx, s): out.append(s[a:m.end()].strip()); a = m.end()
        return [x for x in out + [s[a:].strip()] if x]
    def pack(ps):
        out = []
        for p in ps:
            if out and len(out[-1]) + 1 + len(p) <= limit and len(out[-1]) < 40: out[-1] += " " + p
            else: out.append(p)
        return out
    res = []
    for s in pack(split(t, r"[.!?]+ ")):
        for c in ([s] if len(s) <= limit else pack(split(s, r"[;:,] "))):
            while len(c) > limit:
                k = c.rfind(" ", 0, limit + 1); k = k if k > 0 else limit; res.append(c[:k].strip()); c = c[k:].strip()
            if c: res.append(c)
    return res

class Ahenk(Voice):
    sr = 48000
    def __init__(self, d, prepare, threads=1, variant="f16", steps=16, files=None):
        self.m = json.load(open(f"{d}/ahenk-cep.json")); pick = lambda g: self.m["files"][g].get(variant, self.m["files"][g]["f16"])["file"]
        super().__init__(d, threads, **(files or dict(text=pick("text"), cond=pick("cond"), step=pick("step"), dec=pick("decoder")))); self.prepare, self.steps = prepare, steps
    def pieces(self, text, style="neutral", seed=0, speed=1.0, cfg=2.0, **_):
        import torch
        st = np.array([self.m["styles"].index(style)], np.int64)
        for i, p in enumerate(json.loads(self.prepare(text, speed, self.m["vocab"]))["pieces"]):
            ids, cw, ws = (np.array([p[k]], np.int64) for k in ("ids", "cw", "wstart")); h, dur = self.text.run(None, {"ids": ids, "style": st})[:2]
            d = (dur[0] / np.float32(speed)).astype(np.float32); n = np.clip(np.round(np.bincount(cw[0], d)), 1, 250).astype(int); fw = np.repeat(np.arange(len(n)), n)[:3000]; fp = np.concatenate([np.arange(k) / k for k in n])[:3000].astype(np.float32)
            T = len(fw); cond = self.cond.run(None, dict(h=h, dur=d[None], cw=cw, wstart=ws, fw=fw[None], fp=fp[None]))[0]
            x = torch.randn(1, 1, T, 64, generator=torch.Generator().manual_seed((seed * 1_000_003 + i) % 2 ** 63))[0].numpy()
            for k in range(self.steps): x = self.step.run(None, dict(x=x, cond=cond, t=np.array([k / self.steps], np.float32), dt=np.array([1 / self.steps], np.float32), cfg=np.array([cfg], np.float32)))[0]
            out = []
            for s in range(0, T, 100):
                e = min(T, s + 100); a, b = max(0, s - 8), min(T, e + 8); out.append(self.dec.run(None, {"z": x[:, a:b].transpose(0, 2, 1)})[0][0][(s - a) * 1920:(e - a) * 1920])
            yield p["text"], np.concatenate(out + [np.zeros(round(p["pause"] * 48000))])

class Seda(Voice):
    sr = 22050
    def __init__(self, d, tts_module, threads=1, files=None):
        self.t = tts_module; self.c = json.load(open(f"{d}/config.json")); f = dict(bert="bert.onnx", enc="encoder.onnx", dec="decoder.onnx", **{}); f.update(files or {})
        super().__init__(d, threads, **f); from tokenizers import Tokenizer; from normalizer_tr import Normalizer
        self.tok = Tokenizer.from_file(os.environ["VOICES_SRC"] + "/m/seda/tokenizer.json"); self.tok.enable_truncation(256); self.norm = Normalizer(); self.sym = {s: i for i, s in enumerate(self.c["symbols"])}
    def pieces(self, text, style="normal", emotion=None, seed=0, speed=1.0, **_):
        text = self.norm.normalize(" ".join(text.split()), ambiguity_policy="fallback").normalized_text; pause = False; rng = Mulberry(seed); ns, nw = (.5, .6) if style == "whisper" else (.2, .2)
        for i, piece in enumerate(self.t.split_sentences(text)):
            n = self.t.normalize(piece, set(self.sym))
            if not any(c.isalpha() for c in n): continue
            e = self.tok.encode(n); v = self.bert.run(None, dict(input_ids=np.array([e.ids]), attention_mask=np.array([e.attention_mask]), token_type_ids=np.array([e.type_ids])))[0][0].astype(np.float16).astype(np.float32)
            at = np.zeros(len(n), np.int64)
            for k, (a, b) in enumerate(e.offsets): at[a:b] = k
            for k in range(1, len(n)):
                if n[k] == " ": at[k] = at[k - 1]
            L = 2 * len(n) + 1; x = np.zeros((1, L), np.int64); x[0, 1::2] = [self.sym[c] for c in n]; f = np.zeros((1, L, 512), np.float32); f[0, 1::2] = v[at]; f[0, 0:-1:2] = v[at]; f[0, -1] = v[at[-1]]
            m, ls, g = self.enc.run(["m_p", "logs_p", "g"], dict(x=x, x_lengths=np.array([L]), bert=f, sdp_noise=rng.gauss(2 * L, nw).reshape(1, 2, L), length_scale=np.array([1 / speed], np.float32), sid=np.array([3]),
                eid=np.array([8 if emotion is None else self.c["emotions"].index(emotion)]), stid=np.array([self.c["styles"].index(style)])))
            z = (m + rng.gauss(m.size, ns).reshape(m.shape) * np.exp(ls)).astype(np.float32); T = z.shape[2]; out = [np.zeros(round(.12 * 22050))] if pause else []; s = 0
            while s < T:
                t = min(T, s + (24 if s == 0 else 48)); a, b = max(0, s - 24), min(T, t + 24); out.append(self.dec.run(None, {"z_p": z[:, :, a:b], "g": g})[0][0, 0][(s - a) * 256:(t - a) * 256]); s = t
            pause = piece[-1] in ".!?;:"; yield n, np.concatenate(out)

class Neo(Voice):
    """`ns` is the name space of nano_onuc.py and nano_src.py as neo_axion_nano.py sets it up."""
    sr = 24000
    def __init__(self, d, ns, config, threads=1, files=None):
        super().__init__(d, threads, **(files or dict(front="front.onnx", back="back.onnx"))); self.g, self.c = ns, config; V = ns["VOCAB"]; inv = {v: k for k, v in V.items()}
        self.isph = np.array([i > 3 and inv.get(i, "") not in ns["PUNCT"] and inv.get(i, "") != "▁" and not inv.get(i, "").startswith("[") for i in range(len(V))])
    def render(self, ids, style, noise, speed=1.0):
        h, p = self.front.run(None, dict(ids=np.array([ids], np.int64), style=np.array([style], np.int64), noise=noise[None].astype(np.float32))); p = p[0]
        d = np.maximum(np.round(np.exp(p[:, 0]) / speed), np.where(self.isph[ids], 2, 1)).astype(int); j = np.repeat(np.arange(len(d)), d); S = len(j); pos = (np.arange(S) - np.repeat(np.cumsum(d) - d, d) + .5) / d[j]
        def smooth(x, m, sig):
            r = math.ceil(3 * sig); k = np.exp(-.5 * (np.arange(-r, r + 1) / sig) ** 2); k /= k.sum(); pad = lambda v: np.convolve(np.pad(v, r), k, "valid"); return pad(x * m) / np.maximum(pad(m), 1e-6)
        vo = np.clip(p[j, 4], 0, 1); lf0 = smooth(p[j, 1] + p[j, 2] * (pos - .5), (vo > .5) + 1e-4, 2.5); en = smooth(p[j, 3], np.ones(S), 2.0)
        mag, c, s = self.back.run(None, dict(h=h, index=j.astype(np.int64), prosody=np.stack([lf0, vo, en, pos], -1)[None].astype(np.float32), style=np.array([style], np.int64)))
        return istft(mag[0], c[0], s[0])
    def pieces(self, text, style="normal", seed=0, speed=1.0, **_):
        import re
        sents = self.g["split_sents8"](text); sid = self.c["stiller"].index(style); rng = Mulberry(seed)
        for n, sent in enumerate(sents):
            sent = self.g["front14"](self.g["front9"](sent, self.g["VOCAB"]), False); ids = self.g["encode_toks"](self.g["text_toks8"](sent, self.g["VOCAB"]))
            noise = rng.gauss(len(ids) * 5).reshape(-1, 5) * np.array([.6, 1, 1, 1, 1]); a = self.render(ids, sid, noise, speed)
            yield sent, np.concatenate([a, np.zeros(7200 if n < len(sents) - 1 else 0)])

class Enpe(Voice):
    sr = 24000
    def __init__(self, d, prepare, threads=1, files=None, cfg=None, steps=None):
        self.c = json.load(open(f"{d}/config.json")); super().__init__(d, threads, **(files or dict(enc="encoder.onnx", dec="decoder_step.onnx", voc="vocos_spec.onnx"))); self.prepare = prepare
        self.ids = {s: i for i, s in enumerate(self.c["vocab"])}; self.steps = steps or self.c["recommended_steps"]; self.cfg = self.c.get("recommended_cfg", 1.0) if cfg is None else cfg
    def pieces(self, text, voice="kadin_1", seed=42, speed=1.0, **_):
        sway = self.c["sway_s"]; u = np.arange(self.steps + 1) / self.steps; rng = Mulberry(seed); ts = (u + sway * (np.cos(.5 * np.pi * u) - 1 + u)).astype(np.float32); ts[0], ts[-1] = 0, 1; mean, std = (np.array(self.c[k])[:, None] for k in ("mel_mean", "mel_std"))
        for i, s in enumerate(self.prepare(text)):
            tok = np.array([[self.ids[c] for c in s if c in self.ids]], np.int64); mu, ld, spk = self.enc.run(None, {"tokens": tok, "spk_id": np.array([self.c["voice_map"][voice]])}); d = np.maximum(1, np.floor(np.exp(ld.reshape(-1)) / speed + .5)).astype(int)
            mu = np.repeat(mu.reshape(-1, 100), d, 0).T[None].astype(np.float32); x = rng.gauss(mu.size, .667).reshape(mu.shape)
            for k in range(self.steps):
                f = dict(x_t=x, mu_y=mu, t=ts[k:k + 1], spk_dec=spk); v = self.dec.run(None, f)[0]
                if self.cfg != 1: v0 = self.dec.run(None, dict(f, mu_y=np.zeros_like(mu), spk_dec=np.zeros_like(spk)))[0]; v = v0 + self.cfg * (v - v0)
                x = x + (ts[k + 1] - ts[k]) * v
            mag, c, sn = self.voc.run(None, {"mel": (np.clip(x[0], -4.5, 4.5) * std + mean)[None].astype(np.float32)}); yield s, np.concatenate([istft(mag[0], c[0], sn[0]), np.zeros(5280)])
