"""Offline measurement runner for the Supertonic-3 ONNX weights (research only; not part of the app).

Own implementation of the pipeline described by the upstream MIT sample (read as text, never executed):
text normalisation -> unicode indexer -> duration predictor -> text encoder -> N x vector estimator -> vocoder.
Uses only onnxruntime + numpy + the standard library. Run with the network removed:
    unshare -rn python3 -I supertonic-runner.py --model-dir DIR --voice M1 --threads 4 --steps 8 --out OUT
    unshare -rn python3 -I supertonic-runner.py --model-dir DIR --params      # parameter counts only
"""
import argparse, json, os, re, struct, sys, time, wave
from unicodedata import normalize
import numpy as np
import onnxruntime as ort

TEXTS = {  # Turkish test sentences (quality is NOT judged here)
    "tr100": "Bugün hava çok güzel, akşam arkadaşlarımla sahilde yürüyüş yapıp çay içmeyi düşünüyorum.",
    "tr250": ("Eski kütüphanenin en sessiz köşesinde oturan yaşlı adam, yıllardır aynı kitabı okuyormuş gibi davranırdı. "
              "Oysa her sayfayı çevirdiğinde başka bir hatıraya dalar, pencereden sızan ışığın tozlu raflarda nasıl dolaştığını izlerdi. "
              "Dışarıda yağmur yağıyordu ve kimse acele etmiyordu."),
}

def hwm_mb():
    for line in open("/proc/self/status"):
        if line.startswith("VmHWM:"):
            return int(line.split()[1]) / 1024
    return -1.0

def rss_mb():
    for line in open("/proc/self/status"):
        if line.startswith("VmRSS:"):
            return int(line.split()[1]) / 1024
    return -1.0

def preprocess(text, lang):
    text = normalize("NFKD", text)
    for k, v in {"–": "-", "—": "-", "_": " ", "\u201c": '"', "\u201d": '"', "\u2018": "'", "\u2019": "'", "[": " ", "]": " "}.items():
        text = text.replace(k, v)
    text = re.sub(r"\s+", " ", text).strip()
    if not re.search(r"[.!?;:,'\")\]}…]$", text):
        text += "."
    return f"<{lang}>{text}</{lang}>"

def varint(buf, i):
    shift = result = 0
    while True:
        b = buf[i]; i += 1
        result |= (b & 0x7F) << shift
        if not b & 0x80:
            return result, i
        shift += 7

def fields(buf):
    i = 0
    while i < len(buf):
        key, i = varint(buf, i)
        field, wire = key >> 3, key & 7
        if wire == 0:
            value, i = varint(buf, i)
        elif wire == 1:
            value, i = buf[i:i + 8], i + 8
        elif wire == 2:
            n, i = varint(buf, i); value, i = buf[i:i + n], i + n
        elif wire == 5:
            value, i = buf[i:i + 4], i + 4
        else:
            raise ValueError("unsupported wire type")
        yield field, wire, value

def count_params(path):
    """Sum of initializer element counts (ModelProto.graph=7 -> GraphProto.initializer=5 -> TensorProto.dims=1)."""
    total, dtypes = 0, {}
    model = open(path, "rb").read()
    for f, w, graph in fields(model):
        if f == 7 and w == 2:
            for gf, gw, tensor in fields(graph):
                if gf == 5 and gw == 2:
                    n, dtype = 1, 0
                    dims = []
                    for tf, tw, tv in fields(tensor):
                        if tf == 1:
                            if tw == 0: dims.append(tv)
                            else:
                                j = 0
                                while j < len(tv):
                                    d, j = varint(tv, j); dims.append(d)
                        if tf == 2: dtype = tv
                    for d in dims: n *= d
                    total += n; dtypes[dtype] = dtypes.get(dtype, 0) + n
    return total, dtypes

def load_style(path):
    s = json.load(open(path))
    ttl, dp = s["style_ttl"], s["style_dp"]
    return (np.array(ttl["data"], np.float32).reshape(1, ttl["dims"][1], ttl["dims"][2]),
            np.array(dp["data"], np.float32).reshape(1, dp["dims"][1], dp["dims"][2]))

def mask(lengths, max_len):
    return (np.arange(max_len) < lengths[:, None]).astype(np.float32).reshape(-1, 1, max_len)

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model-dir", required=True); ap.add_argument("--voice", default="M1")
    ap.add_argument("--threads", type=int, default=4); ap.add_argument("--steps", type=int, default=8)
    ap.add_argument("--speed", type=float, default=1.05); ap.add_argument("--runs", type=int, default=3)
    ap.add_argument("--out"); ap.add_argument("--params", action="store_true"); ap.add_argument("--lang", default="tr")
    a = ap.parse_args()
    onnx_dir = os.path.join(a.model_dir, "onnx")
    names = ["duration_predictor", "text_encoder", "vector_estimator", "vocoder"]
    if a.params:
        for n in names:
            total, dt = count_params(os.path.join(onnx_dir, n + ".onnx"))
            print(f"PARAMS {n} {total} dtypes={dt}")
        return
    cfg = json.load(open(os.path.join(onnx_dir, "tts.json")))
    indexer = json.load(open(os.path.join(onnx_dir, "unicode_indexer.json")))
    sr, chunk = cfg["ae"]["sample_rate"], cfg["ae"]["base_chunk_size"] * cfg["ttl"]["chunk_compress_factor"]
    ldim = cfg["ttl"]["latent_dim"] * cfg["ttl"]["chunk_compress_factor"]
    opts = ort.SessionOptions(); opts.intra_op_num_threads = a.threads; opts.inter_op_num_threads = 1
    base_rss = rss_mb(); t0 = time.perf_counter(); sess = {}
    for n in names:
        t = time.perf_counter()
        sess[n] = ort.InferenceSession(os.path.join(onnx_dir, n + ".onnx"), sess_options=opts, providers=["CPUExecutionProvider"])
        print(f"LOAD {n} {time.perf_counter() - t:.2f}s")
    load_s = time.perf_counter() - t0
    print(f"LOADED total={load_s:.2f}s rss_before={base_rss:.0f}MB rss_after={rss_mb():.0f}MB hwm_after_load={hwm_mb():.0f}MB threads={a.threads} steps={a.steps}")
    ttl, dp = load_style(os.path.join(a.model_dir, "voice_styles", a.voice + ".json"))
    rng = np.random.default_rng(1)
    for label, text in TEXTS.items():
        for run in range(a.runs):
            t_start = time.perf_counter(); stage = {}
            t = time.perf_counter(); s = preprocess(text, a.lang)
            ids = np.array([[indexer[ord(c)] for c in s]], np.int64); tmask = mask(np.array([ids.shape[1]]), ids.shape[1])
            stage["prep"] = time.perf_counter() - t
            t = time.perf_counter(); dur = sess["duration_predictor"].run(None, {"text_ids": ids, "style_dp": dp, "text_mask": tmask})[0] / a.speed
            stage["duration"] = time.perf_counter() - t
            t = time.perf_counter(); emb = sess["text_encoder"].run(None, {"text_ids": ids, "style_ttl": ttl, "text_mask": tmask})[0]
            stage["text_enc"] = time.perf_counter() - t
            wav_len = (dur * sr).astype(np.int64); latent_len = int((wav_len.max() + chunk - 1) // chunk)
            lmask = mask((wav_len + chunk - 1) // chunk, latent_len)
            xt = rng.standard_normal((1, ldim, latent_len)).astype(np.float32) * lmask
            total = np.array([a.steps], np.float32); t = time.perf_counter()
            for step in range(a.steps):
                xt = sess["vector_estimator"].run(None, {"noisy_latent": xt, "text_emb": emb, "style_ttl": ttl, "text_mask": tmask,
                                                         "latent_mask": lmask, "current_step": np.array([step], np.float32), "total_step": total})[0]
            stage["estimator"] = time.perf_counter() - t
            t = time.perf_counter(); wav = sess["vocoder"].run(None, {"latent": xt})[0]
            stage["vocoder"] = time.perf_counter() - t
            wall = time.perf_counter() - t_start
            audio_s = float(dur[0])  # predicted duration; actual samples reported below
            samples = wav.shape[-1]
            print(f"SYNTH {label} run={run} chars={len(text)} wall={wall:.2f}s audio_pred={audio_s:.2f}s samples={samples} audio_out={samples / sr:.2f}s "
                  f"RTF={wall / (samples / sr):.3f} " + " ".join(f"{k}={v:.2f}" for k, v in stage.items()) + f" hwm={hwm_mb():.0f}MB rss={rss_mb():.0f}MB")
            if a.out and run == 0:
                os.makedirs(a.out, exist_ok=True)
                pcm = (np.clip(wav.reshape(-1), -1, 1) * 32767).astype("<i2")
                with wave.open(os.path.join(a.out, f"{label}-{a.voice}-t{a.threads}-s{a.steps}.wav"), "wb") as w:
                    w.setnchannels(1); w.setsampwidth(2); w.setframerate(sr); w.writeframes(pcm.tobytes())
    print(f"FINAL hwm={hwm_mb():.0f}MB rss={rss_mb():.0f}MB sample_rate={sr}")

if __name__ == "__main__":
    main()
