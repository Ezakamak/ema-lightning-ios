"""onnxruntime ile uçtan uca TTS (PyTorch'a bağımlı değil; yalnızca metin ön ucu yazgi_tts.frontend/text kullanılır).
Aynı ayrıştırma uygulama tarafında (JS/Swift) yeniden yazılacak: ön uç kuralları + bu döngü."""
import json, time, numpy as np, onnxruntime as ort
from common import *
import sys as _s, types as _t
if "yazgi_tts" not in _s.modules:   # paket __init__'ini (torch'u içe aktarır) atla: yalnızca ön uç modüllerini yükle -> RSS ölçümü torch'suz
    _p = _t.ModuleType("yazgi_tts"); _p.__path__ = [str(HF / "yazgi_tts")]; _s.modules["yazgi_tts"] = _p
from yazgi_tts.frontend import chunks, normalize
from yazgi_tts.text import encode

def gumbel(rng, shape):
    u = rng.random(shape, dtype=np.float32).clip(1e-10, 1.0)
    return (-np.log(-np.log(u))).astype(np.float32)

class OrtYazgi:
    def __init__(self, d, threads=4, providers=("CPUExecutionProvider",), opt=ort.GraphOptimizationLevel.ORT_ENABLE_ALL, names=None):
        d = Path(d); so = ort.SessionOptions(); so.intra_op_num_threads = threads; so.graph_optimization_level = opt
        names = names or {}
        mk = lambda n: ort.InferenceSession(str(d / names.get(n, n + ".onnx")), so, providers=list(providers))
        self.pe, self.tk, self.tl, self.cd = mk("prefix_embed"), mk("talker"), mk("tail"), mk("codec_decoder")
        self.voices = dict(np.load(d / "voice_tokens.npz"))
        self.silence = np.load(d / "silence_frame.npy")           # [16] int64: 1 sn sessizliğin orta karesi (kodek kodlayıcıdan, bir kez)
        self.timing = {"talker": 0.0, "tail": 0.0, "codec": 0.0, "frames": 0}

    def gen_chunk(self, ids, voice, rng, greedy=False, temperature=0.8, pred_temperature=0.3, max_frames=None, return_noise=False):
        max_frames = max_frames or 40 + 2 * len(ids)
        x = self.pe.run(None, {"voice_tokens": self.voices[voice][None], "text_ids": np.array([ids], np.int64)})[0]
        pk = np.zeros((12, 1, 8, 0, 64), np.float32); pv = pk.copy()
        inv_t = np.array(1.0 if greedy else 1 / temperature, np.float32); inv_tp = np.array(1.0 if greedy else 1 / pred_temperature, np.float32)
        frames = []
        for _ in range(max_frames):
            t0 = time.perf_counter()
            h, pk, pv = self.tk.run(None, {"x": x, "past_k": pk, "past_v": pv}); t1 = time.perf_counter()
            nf = np.zeros((1, 2049), np.float32) if greedy else gumbel(rng, (1, 2049))
            nr = np.zeros((15, 2048), np.float32) if greedy else gumbel(rng, (15, 2048))
            frame, eos, x = self.tl.run(None, {"h": h, "noise_first": nf, "noise_rest": nr, "inv_t": inv_t, "inv_tp": inv_tp})
            t2 = time.perf_counter(); self.timing["talker"] += t1 - t0; self.timing["tail"] += t2 - t1; self.timing["frames"] += 1
            if eos[0]: break
            frames.append(frame[0])
        return np.array(frames, np.int64).reshape(-1, 16)

    def decode(self, codes):
        t0 = time.perf_counter()
        a = self.cd.run(None, {"codes": codes.T[None].astype(np.int64)})[0][0]
        self.timing["codec"] += time.perf_counter() - t0
        return a

    def say(self, text, voice="male-01", seed=0, greedy=False, **kw):
        rng = np.random.default_rng(seed); joined = []
        for ch in chunks(normalize(text)):
            ids = encode(ch)
            if not ids: continue
            codes = self.gen_chunk(ids, voice, rng, greedy, **kw)
            if len(codes):
                pause = 0.35 if ch.rstrip()[-1:] in ".!?…" else 0.2
                joined += [codes, np.tile(self.silence, (max(1, round(pause * 12.5)), 1))]
        if not joined: return np.zeros(2400, np.float32)
        a = self.decode(np.concatenate(joined[:-1]))
        n_in, n_out = min(240, len(a) // 2), min(720, len(a) // 2)   # synth.fade ile aynı
        a = a.copy(); a[:n_in] *= np.linspace(0, 1, n_in, dtype=np.float32); a[-n_out:] *= np.linspace(1, 0, n_out, dtype=np.float32)
        return a
