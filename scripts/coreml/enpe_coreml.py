#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Enpe AI TTS Turbo6 -> Core ML: conversion, numerical parity, per-compute-unit latency and compute-plan report.

Research tooling, not shipped in the app. The pinned ONNX files (Apache-2.0, Enpeai/enpe-ai-tts) are INT8 with dynamic
activation quantisation (DynamicQuantizeLinear + MatMulInteger), which Core ML has no operator for and the Neural Engine
does not run. Steps:

  1. weights are dequantised to float32 (enpe_dequant.py);
  2. each graph is fixed to a bucket size (onnx-simplifier) and given a padding mask (attention bias + convolution mask), so a
     sentence shorter than its bucket produces the same numbers as the exact-length graph (checked here, ORT float32);
  3. float16 ML Programs are converted and merged into one multi-function package per network (weights stored once, iOS 18);
  4. on macOS: parity against the original INT8 ONNX files, end-to-end sentence timing on CPU / GPU / Neural Engine, compute plan.

  python3 enpe_coreml.py --out DIR [--src DIR_WITH_ONNX] [--convert-only]
"""
import argparse, hashlib, json, os, statistics, sys, time, types, urllib.request, warnings
warnings.filterwarnings("ignore")

REV = "45d601afa3b88f06445a4f0d43e14d9b0d096eae"
BASE = f"https://huggingface.co/Enpeai/enpe-ai-tts/resolve/{REV}/onnx_turbo_6adim/"
FILES = {"encoder.onnx": "02aa9894", "decoder_step.onnx": "3b06bdda", "vocos_spec.onnx": "df32f995", "config.json": "a949a63b"}  # SHA-256 prefixes
TOKEN_BUCKETS = [64, 128, 192]
FRAME_BUCKETS = [256, 512, 1024, 1536]
OUTPUT_NAMES = {"encoder": ["mu_x", "log_dur", "spk_dec"], "decoder": ["vel"], "vocos": ["mag", "cos_p", "sin_p"]}
HERE = os.path.dirname(os.path.abspath(__file__))


def fetch(src, out):
    os.makedirs(out, exist_ok=True)
    for name, prefix in FILES.items():
        if src and os.path.exists(os.path.join(src, name)):
            data = open(os.path.join(src, name), "rb").read()
        else:
            print("download", name); data = urllib.request.urlopen(BASE + name, timeout=300).read()
        digest = hashlib.sha256(data).hexdigest()
        assert digest.startswith(prefix), f"{name}: unexpected SHA-256 {digest}"
        open(os.path.join(out, name), "wb").write(data)


def stub_torchvision():
    tv = types.ModuleType("torchvision"); tv.ops = types.ModuleType("torchvision.ops")
    def nope(*a, **k): raise NotImplementedError
    tv.ops.nms = tv.ops.roi_align = tv.ops.batched_nms = nope
    sys.modules["torchvision"] = tv; sys.modules["torchvision.ops"] = tv.ops   # onnx2torch imports it only for NMS, which this graph never uses


def masked_graph(kind, bucket, onnx_dir):
    """Fixed-size, padding-masked float32 ONNX for one network and bucket; verified against the exact-length graph."""
    import numpy as np, onnx, onnxruntime as ort
    from onnxsim import simplify
    from enpe_dequant import add_padding_mask, fix_open_clip
    if kind == "encoder":
        src, shapes = f"{onnx_dir}/encoder.fp32.onnx", {"tokens": [1, bucket], "spk_id": [1]}
    elif kind == "decoder":
        src, shapes = f"{onnx_dir}/decoder_step.fp32.onnx", {"x_t": [1, 100, bucket], "mu_y": [1, 100, bucket], "t": [1], "spk_dec": [1, 384]}
    else:
        src, shapes = f"{onnx_dir}/vocos_spec.onnx", {"mel": [1, 100, bucket]}
    simplified, ok = simplify(onnx.load(src), overwrite_input_shapes=shapes)
    assert ok, f"onnxsim could not validate {kind} {bucket}"
    base = f"{onnx_dir}/{kind}_{bucket}"
    onnx.save(simplified, base + ".sim.onnx")
    if kind == "vocos":
        fix_open_clip(base + ".sim.onnx", base + ".sim.onnx")
    add_padding_mask(base + ".sim.onnx", base + ".masked.onnx", bucket)
    # numerical check of the masking idea on this very file: exact-length graph vs padded + masked graph
    rng = np.random.default_rng(bucket)
    n = max(8, bucket * 3 // 5)
    exact = ort.InferenceSession(src, providers=["CPUExecutionProvider"]); padded = ort.InferenceSession(base + ".masked.onnx", providers=["CPUExecutionProvider"])
    mask = np.zeros((1, 1, bucket), np.float32); mask[..., :n] = 1
    bias = np.where(mask > 0, 0, -1e4).astype(np.float32)[:, :, None, :]
    if kind == "encoder":
        t = rng.integers(1, 42, size=(1, n)).astype(np.int64); sp = np.array([7], dtype=np.int64)
        ref = exact.run(None, {"tokens": t, "spk_id": sp}); tp = np.zeros((1, bucket), np.int64); tp[:, :n] = t
        got = padded.run(None, {"tokens": tp, "spk_id": sp, "pad_mask": mask, "pad_bias": bias})
        got = [g[:, :n] if g.ndim >= 2 and g.shape[1] == bucket else g for g in got]
    elif kind == "decoder":
        x = rng.standard_normal((1, 100, n)).astype(np.float32); mu = rng.standard_normal((1, 100, n)).astype(np.float32) * .5
        spk = rng.standard_normal((1, 384)).astype(np.float32) * .3; tt = np.array([.4], np.float32)
        ref = exact.run(None, {"x_t": x, "mu_y": mu, "t": tt, "spk_dec": spk})
        xp = np.zeros((1, 100, bucket), np.float32); xp[..., :n] = x; mp = np.zeros_like(xp); mp[..., :n] = mu
        got = [g[..., :n] for g in padded.run(None, {"x_t": xp, "mu_y": mp, "t": tt, "spk_dec": spk, "pad_mask": mask, "pad_bias": bias})]
    else:
        mel = rng.standard_normal((1, 100, n)).astype(np.float32) * .8
        ref = exact.run(None, {"mel": mel}); mp = np.zeros((1, 100, bucket), np.float32); mp[..., :n] = mel
        got = [g[..., :n] for g in padded.run(None, {"mel": mp, "pad_mask": mask})]
    err = max(float(np.linalg.norm(r - g) / max(1e-9, np.linalg.norm(r))) for r, g in zip(ref, got))
    print(f"mask-check {kind} bucket={bucket} n={n} max relative error {err:.2e}")
    assert err < 1e-4, f"padding mask is not exact for {kind} {bucket}: {err}"
    return base + ".masked.onnx"


def convert(kind, bucket, onnx_dir, models):
    import numpy as np, torch, onnx2torch, coremltools as ct
    stub_torchvision()
    torch.set_grad_enabled(False)
    path = masked_graph(kind, bucket, onnx_dir)
    module = onnx2torch.convert(path).eval()
    mask = torch.ones(1, 1, bucket); bias = torch.zeros(1, 1, 1, bucket)
    mask_in = [ct.TensorType(name="pad_mask", shape=(1, 1, bucket))]
    bias_in = [ct.TensorType(name="pad_bias", shape=(1, 1, 1, bucket))]
    if kind == "encoder":
        example = (torch.randint(1, 42, (1, bucket)), torch.tensor([2]), mask, bias)
        inputs = [ct.TensorType(name="tokens", shape=(1, bucket), dtype=np.int32), ct.TensorType(name="spk_id", shape=(1,), dtype=np.int32)] + mask_in + bias_in
    elif kind == "decoder":
        example = (torch.randn(1, 100, bucket), torch.randn(1, 100, bucket), torch.tensor([0.5]), torch.randn(1, 384), mask, bias)
        inputs = [ct.TensorType(name="x_t", shape=(1, 100, bucket)), ct.TensorType(name="mu_y", shape=(1, 100, bucket)),
                  ct.TensorType(name="t", shape=(1,)), ct.TensorType(name="spk_dec", shape=(1, 384))] + mask_in + bias_in
    else:
        example = (torch.randn(1, 100, bucket), mask)
        inputs = [ct.TensorType(name="mel", shape=(1, 100, bucket))] + mask_in
    traced = torch.jit.trace(module, example, strict=False)
    # Explicit output names: the three Vocos outputs have identical shapes, so the app has to find them by name.
    outputs = [ct.TensorType(name=n) for n in OUTPUT_NAMES[kind]]
    model = ct.convert(traced, inputs=inputs, outputs=outputs, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS18,
                       compute_precision=ct.precision.FLOAT16)
    out = os.path.join(models, f"{kind}_{bucket}.mlpackage"); model.save(out)
    print(f"converted {kind} bucket={bucket} {folder_mb(out)} MB", flush=True)
    return out


def merge(kind, buckets, models):
    """One package per network with one function per bucket: the weights are stored once."""
    import coremltools as ct
    print(f"merging {kind} buckets {buckets}", flush=True)
    desc = ct.utils.MultiFunctionDescriptor()
    for b in buckets:
        desc.add_function(os.path.join(models, f"{kind}_{b}.mlpackage"), src_function_name="main", target_function_name=f"b{b}")
    desc.default_function_name = f"b{buckets[0]}"
    out = os.path.join(models, f"{kind}.mlpackage")
    ct.utils.save_multifunction(desc, out)
    return out


PROBE = """
import sys, coremltools as ct
unit = getattr(ct.ComputeUnit, sys.argv[3])
fn = sys.argv[2] if sys.argv[2] != "-" else None
m = ct.models.MLModel(sys.argv[1], function_name=fn, compute_units=unit)
print("loaded")
"""


def probe(path, function, unit):
    """Load a model in a child process: a native crash in Core ML must not take the whole run down. Returns 'ok', 'crash signal N' or 'error'."""
    import subprocess
    try:
        r = subprocess.run([sys.executable, "-c", PROBE, path, function or "-", unit], capture_output=True, text=True, timeout=600)
    except subprocess.TimeoutExpired:
        return "timeout"
    if r.returncode == 0 and "loaded" in r.stdout: return "ok"
    if r.returncode < 0: return f"crash signal {-r.returncode}"
    return f"error exit {r.returncode}: {(r.stderr or '').strip().splitlines()[-1:]}"


def folder_mb(path):
    return round(sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(path) for f in fs) / 1e6, 1)


def bucket_for(n, buckets):
    for b in buckets:
        if n <= b: return b
    raise ValueError(f"{n} exceeds the largest bucket {buckets[-1]}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True); ap.add_argument("--src"); ap.add_argument("--convert-only", action="store_true")
    ap.add_argument("--runs", type=int, default=3); ap.add_argument("--phase", choices=["all", "refs", "bench", "unit", "plan"], default="all"); ap.add_argument("--unit"); ap.add_argument("--mode", choices=["merged", "single"])
    a = ap.parse_args()
    if a.phase != "all": return benchmark(a)
    stub_torchvision()   # before anything imports torch/onnx2torch: the installed torchvision may not match the torch version
    import numpy as np
    sys.path.insert(0, HERE)
    from enpe_dequant import dequantize
    onnx_dir = os.path.join(a.out, "onnx"); fetch(a.src, onnx_dir)
    for n in ("encoder", "decoder_step"): dequantize(f"{onnx_dir}/{n}.onnx", f"{onnx_dir}/{n}.fp32.onnx")
    models = os.path.join(a.out, "models"); os.makedirs(models, exist_ok=True)
    for b in TOKEN_BUCKETS: convert("encoder", b, onnx_dir, models)
    for b in FRAME_BUCKETS: convert("decoder", b, onnx_dir, models); convert("vocos", b, onnx_dir, models)
    package = {"encoder": merge("encoder", TOKEN_BUCKETS, models), "decoder": merge("decoder", FRAME_BUCKETS, models), "vocos": merge("vocos", FRAME_BUCKETS, models)}
    sizes = {k: folder_mb(v) for k, v in package.items()}
    print("merged packages (MB):", json.dumps(sizes), "| separate bucket packages total MB:", folder_mb(models) - sum(sizes.values()))
    if a.convert_only: return
    if sys.platform != "darwin": sys.exit("prediction and compute plans need macOS")
    # Core ML must not share a process with torch / onnx2torch / onnxruntime (loading a model crashed there with a segfault):
    # the ONNX reference runs in one child process, the Core ML benchmark in another.
    import subprocess
    for phase in ("refs", "bench"):
        rc = subprocess.run([sys.executable, "-X", "faulthandler", "-u", os.path.abspath(__file__), "--out", a.out, "--phase", phase]).returncode
        if rc: sys.exit(f"phase {phase} failed with exit code {rc}")


def benchmark(a):
    import numpy as np, pickle
    onnx_dir = os.path.join(a.out, "onnx"); models = os.path.join(a.out, "models")
    package = {k: os.path.join(models, f"{k}.mlpackage") for k in ("encoder", "decoder", "vocos")}
    sizes = {k: folder_mb(v) for k, v in package.items()}
    refs_file = os.path.join(a.out, "refs.pkl")
    if a.phase == "refs": import onnxruntime as ort
    elif a.phase in ("unit", "plan"): import coremltools as ct
    cfg = json.load(open(f"{onnx_dir}/config.json")); fx = json.load(open(os.path.join(HERE, "fixture-sentences.json")))
    mean = np.array(cfg["mel_mean"], np.float32)[:, None]; std = np.array(cfg["mel_std"], np.float32)[:, None]
    steps = int(cfg["recommended_steps"]); sway = float(cfg["sway_s"])
    ts = [i / steps + sway * (np.cos(.5 * np.pi * i / steps) - 1 + i / steps) for i in range(steps + 1)]; ts[0] = 0; ts[-1] = 1
    if a.phase == "refs":
        S = lambda p: ort.InferenceSession(p, providers=["CPUExecutionProvider"])
        ref = {"enc": S(f"{onnx_dir}/encoder.onnx"), "dec": S(f"{onnx_dir}/decoder_step.onnx"), "voc": S(f"{onnx_dir}/vocos_spec.onnx")}
    spk_id = np.array([fx["speaker"]], np.int64)

    def run_pipeline(enc, dec, voc, ids, noise):
        """enc/dec/voc take exact-length arrays and return exact-length arrays. Returns mel, mag, cos, sin and per-stage seconds."""
        t0 = time.perf_counter()
        mu_x, log_dur, spk = enc(np.array([ids], np.int64))
        t1 = time.perf_counter()
        d = np.maximum(1, np.round(np.exp(log_dur[0]))).astype(int); frames = int(d.sum())
        mu_y = np.repeat(mu_x[0], d, axis=0).T.astype(np.float32); x = noise[:, :frames].copy()
        for s in range(steps):
            v = dec(x, mu_y, np.array([ts[s]], np.float32), spk)
            x = (x + (ts[s + 1] - ts[s]) * v).astype(np.float32)
        t2 = time.perf_counter()
        mel = (np.clip(x, -4.5, 4.5) * std + mean).astype(np.float32)
        mag, cs, sn = voc(mel)
        t3 = time.perf_counter()
        return mel, mag, cs, sn, frames, (t1 - t0, t2 - t1, t3 - t2)

    ref_enc = lambda tok: tuple(ref["enc"].run(None, {"tokens": tok, "spk_id": spk_id}))
    ref_dec = lambda x, mu, t, sp: ref["dec"].run(None, {"x_t": x[None], "mu_y": mu[None], "t": t, "spk_dec": sp})[0][0]
    ref_voc = lambda mel: tuple(o[0] for o in ref["voc"].run(None, {"mel": mel[None]}))

    def ola_wave(mag, cs, sn):
        spec = mag * (cs + 1j * sn); frame = np.fft.irfft(spec, n=1024, axis=0) * np.hanning(1024)[:, None]
        out = np.zeros(256 * (frame.shape[1] - 1) + 1024)
        for i in range(frame.shape[1]): out[i * 256:i * 256 + 1024] += frame[:, i]
        return out

    rng = np.random.default_rng(1)
    noises = [(rng.standard_normal((100, 2000)) * 0.667).astype(np.float32) for _ in fx["sentences"]]
    if a.phase == "refs":
        refs, info = [], []
        for sent, noise in zip(fx["sentences"], noises):
            t = time.perf_counter(); r = run_pipeline(ref_enc, ref_dec, ref_voc, sent["ids"], noise); refs.append(r)
            info.append({"tokens": len(sent["ids"]), "frames": r[4], "seconds_of_audio": round(r[4] * 256 / 24000, 2), "onnx_int8_seconds": round(time.perf_counter() - t, 3)})
        pickle.dump((refs, info), open(refs_file, "wb"))
        print("reference outputs written", flush=True)
        return
    refs, info = pickle.load(open(refs_file, "rb"))
    probes, merged_ok = {}, {}
    if a.phase == "bench":
        for kind, buckets in (("encoder", TOKEN_BUCKETS), ("decoder", FRAME_BUCKETS), ("vocos", FRAME_BUCKETS)):
            merged_ok[kind] = True
            for b in buckets:
                for unit in ("CPU_ONLY", "ALL"):
                    r = probe(package[kind], f"b{b}", unit); probes[f"{kind}.b{b}.{unit}.merged"] = r
                    print(f"PROBE {kind} merged function b{b} {unit}: {r}", flush=True)
                    if r != "ok": merged_ok[kind] = False
                r = probe(os.path.join(models, f"{kind}_{b}.mlpackage"), None, "CPU_ONLY"); probes[f"{kind}.b{b}.CPU_ONLY.single"] = r
                print(f"PROBE {kind} single package bucket {b} CPU_ONLY: {r}", flush=True)
        print("merged packages usable:", merged_ok, flush=True)
    if a.phase == "bench":
        import subprocess, importlib.metadata
        report = {"platform": sys.platform, "machine": os.uname().machine, "coremltools": importlib.metadata.version("coremltools"), "package_mb": sizes,
                  "sentences": info, "units": {}, "plan": {}, "probes": probes, "merged_ok": merged_ok}
        def child(*extra):
            return subprocess.run([sys.executable, "-X", "faulthandler", "-u", os.path.abspath(__file__), "--out", a.out, *extra]).returncode
        for uname in ("CPU_ONLY", "CPU_AND_GPU", "CPU_AND_NE", "ALL"):
            attempts = []
            for mode in (["merged", "single"] if all(merged_ok.values()) else ["single"]):
                f = os.path.join(a.out, f"unit-{uname}.json")
                if os.path.exists(f): os.remove(f)
                rc = child("--phase", "unit", "--unit", uname, "--mode", mode)
                if rc == 0 and os.path.exists(f):
                    entry = json.load(open(f)); entry["mode"] = mode; entry["failed_attempts"] = attempts; break
                attempts.append(f"{mode}: exit code {rc}"); entry = {"error": "; ".join(attempts)}
            report["units"][uname] = entry
        f = os.path.join(a.out, "plan.json")
        rc = child("--phase", "plan")
        report["plan"] = json.load(open(f)) if rc == 0 and os.path.exists(f) else {"error": f"exit code {rc}"}
        json.dump(report, open(os.path.join(a.out, "coreml-report.json"), "w"), indent=1)
        print(json.dumps(report, indent=1))
        return
    if a.phase == "plan":
        plan = {}
        try:
            from coremltools.models.compute_plan import MLComputePlan
            for kind in ("encoder", "decoder", "vocos"):
                compiled = ct.utils.compile_model(package[kind])
                counts = {}
                mplan = MLComputePlan.load_from_path(compiled, compute_units=ct.ComputeUnit.ALL)
                fn_ = mplan.model_structure.program.functions[next(iter(mplan.model_structure.program.functions))]
                for op in fn_.block.operations:
                    if op.operator_name == "const": continue
                    usage = mplan.get_compute_device_usage_for_mlprogram_operation(op)
                    dev = type(usage.preferred_compute_device).__name__ if usage else "none"
                    counts[dev] = counts.get(dev, 0) + 1
                plan[kind] = counts
        except Exception as e: plan["error"] = repr(e)[:300]
        json.dump(plan, open(os.path.join(a.out, "plan.json"), "w"))
        return
    merged_ok = {k: a.mode == "merged" for k in package}
    units = {a.unit: getattr(ct.ComputeUnit, a.unit)}
    for uname, unit in units.items():
        entry = {"load_seconds": {}, "per_sentence": [], "total_seconds_second_pass": None}
        cache = {}
        def fn(kind, bucket):
            key = (kind, bucket)
            if key not in cache:
                t = time.perf_counter(); cache[key] = (ct.models.MLModel(package[kind], function_name=f"b{bucket}", compute_units=unit) if merged_ok[kind]
                              else ct.models.MLModel(os.path.join(models, f"{kind}_{bucket}.mlpackage"), compute_units=unit))
                entry["load_seconds"][f"{kind}_{bucket}"] = round(time.perf_counter() - t, 2)
            return cache[key]
        def cm_enc(tok):
            n = tok.shape[1]; b = bucket_for(n, TOKEN_BUCKETS); m = fn("encoder", b)
            tp = np.zeros((1, b), np.int32); tp[:, :n] = tok; mask = np.zeros((1, 1, b), np.float32); mask[..., :n] = 1
            o = m.predict({"tokens": tp, "spk_id": spk_id.astype(np.int32), "pad_mask": mask, "pad_bias": np.where(mask > 0, 0, -1e4).astype(np.float32)[:, :, None, :]})
            r = [np.asarray(o[k]) for k in OUTPUT_NAMES["encoder"]]
            return r[0][:, :n], r[1][:, :n], r[2]
        def cm_dec(x, mu, t, sp):
            n = x.shape[1]; b = bucket_for(n, FRAME_BUCKETS); m = fn("decoder", b)
            xp = np.zeros((1, 100, b), np.float32); xp[0, :, :n] = x; mp = np.zeros_like(xp); mp[0, :, :n] = mu
            mask = np.zeros((1, 1, b), np.float32); mask[..., :n] = 1
            o = m.predict({"x_t": xp, "mu_y": mp, "t": t, "spk_dec": sp, "pad_mask": mask, "pad_bias": np.where(mask > 0, 0, -1e4).astype(np.float32)[:, :, None, :]})
            return np.asarray(o["vel"])[0][:, :n]
        def cm_voc(mel):
            n = mel.shape[1]; b = bucket_for(n, FRAME_BUCKETS); m = fn("vocos", b)
            mp = np.zeros((1, 100, b), np.float32); mp[0, :, :n] = mel; mask = np.zeros((1, 1, b), np.float32); mask[..., :n] = 1
            o = m.predict({"mel": mp, "pad_mask": mask})
            return tuple(np.asarray(o[k])[0][:, :n] for k in OUTPUT_NAMES["vocos"])
        try:
            for pass_no in (1, 2):   # pass 1 includes model load / on-device compilation, pass 2 is the steady state
                total = 0.0
                for i, (sent, noise) in enumerate(zip(fx["sentences"], noises)):
                    t = time.perf_counter(); r = run_pipeline(cm_enc, cm_dec, cm_voc, sent["ids"], noise); dt = time.perf_counter() - t; total += dt
                    if pass_no == 2:
                        rm, rmag, rc, rs, rf, _ = refs[i]
                        wave_ref, wave = ola_wave(rmag, rc, rs), ola_wave(r[1], r[2], r[3])
                        n = min(len(wave_ref), len(wave))
                        snr = 10 * np.log10(np.sum(wave_ref[:n] ** 2) / max(1e-12, np.sum((wave_ref[:n] - wave[:n]) ** 2)))
                        entry["per_sentence"].append({"frames": r[4], "ref_frames": rf, "seconds": round(dt, 3), "stage_seconds": [round(x, 3) for x in r[5]],
                            "mel_rel_error": round(float(np.linalg.norm(rm[:, :min(rf, r[4])] - r[0][:, :min(rf, r[4])]) / np.linalg.norm(rm[:, :min(rf, r[4])])), 4),
                            "waveform_snr_db_vs_int8_onnx": round(float(snr), 1), "audio_seconds": round(r[4] * 256 / 24000, 2)})
                if pass_no == 1: entry["first_pass_seconds"] = round(total, 2)
                else: entry["total_seconds_second_pass"] = round(total, 3)
            audio = sum(p["audio_seconds"] for p in entry["per_sentence"])
            entry["real_time_factor_second_pass"] = round(entry["total_seconds_second_pass"] / audio, 3)
        except Exception as e:
            entry["error"] = repr(e)[:400]
        json.dump(entry, open(os.path.join(a.out, f"unit-{uname}.json"), "w"))


if __name__ == "__main__": main()
