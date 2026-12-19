#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Enpe AI TTS Turbo6 -> Core ML: conversion, numerical parity, per-compute-unit latency and compute-plan report.

Research tooling, not shipped in the app. The pinned ONNX files (Apache-2.0, Enpeai/enpe-ai-tts) are INT8 with dynamic
activation quantisation (DynamicQuantizeLinear + MatMulInteger), which Core ML has no operator for and the Neural Engine
does not run. The weights are dequantised to float32 (enpe_dequant.py), then converted to a float16 ML Program.

  python3 enpe_coreml.py --out DIR [--src DIR_WITH_ONNX] [--convert-only]
"""
import argparse, hashlib, json, os, statistics, sys, time, types, urllib.request, warnings
warnings.filterwarnings("ignore")

REV = "45d601afa3b88f06445a4f0d43e14d9b0d096eae"
BASE = f"https://huggingface.co/Enpeai/enpe-ai-tts/resolve/{REV}/onnx_turbo_6adim/"
FILES = {
    "encoder.onnx": "02aa9894", "decoder_step.onnx": "3b06bdda", "vocos_spec.onnx": "df32f995",
}  # first 8 hex digits of the SHA-256 (full values are in App/Infrastructure/VoicePack.swift)
FULL = {}

def fetch(src, out):
    os.makedirs(out, exist_ok=True)
    for name, prefix in FILES.items():
        dest = os.path.join(out, name)
        if src and os.path.exists(os.path.join(src, name)):
            data = open(os.path.join(src, name), "rb").read()
        else:
            print("download", name); data = urllib.request.urlopen(BASE + name, timeout=300).read()
        digest = hashlib.sha256(data).hexdigest()
        assert digest.startswith(prefix), f"{name}: unexpected SHA-256 {digest}"
        open(dest, "wb").write(data)

def stub_torchvision():
    tv = types.ModuleType("torchvision"); tv.ops = types.ModuleType("torchvision.ops")
    def nope(*a, **k): raise NotImplementedError
    tv.ops.nms = tv.ops.roi_align = tv.ops.batched_nms = nope
    sys.modules.setdefault("torchvision", tv); sys.modules.setdefault("torchvision.ops", tv.ops)

def convert(onnx_path, name, example, inputs, out):
    stub_torchvision()
    import torch, onnx2torch, coremltools as ct
    torch.set_grad_enabled(False)
    module = onnx2torch.convert(onnx_path).eval()
    traced = torch.jit.trace(module, example, strict=False)
    model = ct.convert(traced, inputs=inputs, convert_to="mlprogram", minimum_deployment_target=ct.target.iOS17,
                       compute_precision=ct.precision.FLOAT16)
    path = os.path.join(out, name + ".mlpackage"); model.save(path); return path

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True); ap.add_argument("--src"); ap.add_argument("--convert-only", action="store_true")
    ap.add_argument("--tokens", type=int, default=64); ap.add_argument("--frames", type=int, nargs="+", default=[128, 256, 512])
    ap.add_argument("--runs", type=int, default=8)
    a = ap.parse_args()
    import numpy as np, coremltools as ct
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    from enpe_dequant import dequantize, fix_open_clip
    onnx_dir = os.path.join(a.out, "onnx"); fetch(a.src, onnx_dir)
    for n in ("encoder", "decoder_step"): dequantize(f"{onnx_dir}/{n}.onnx", f"{onnx_dir}/{n}.fp32.onnx")
    import shutil; shutil.copy(f"{onnx_dir}/vocos_spec.onnx", f"{onnx_dir}/vocos_spec.fixed.onnx")
    import torch
    models = os.path.join(a.out, "models"); os.makedirs(models, exist_ok=True)
    paths = {}
    paths["encoder"] = convert(f"{onnx_dir}/encoder.fp32.onnx", f"encoder_{a.tokens}",
        (torch.randint(1, 42, (1, a.tokens)), torch.tensor([2])),
        [ct.TensorType(name="tokens", shape=(1, a.tokens), dtype=np.int32), ct.TensorType(name="spk_id", shape=(1,), dtype=np.int32)], models)
    for f in a.frames:
        paths[f"decoder_{f}"] = convert(f"{onnx_dir}/decoder_step.fp32.onnx", f"decoder_step_{f}",
            (torch.randn(1, 100, f), torch.randn(1, 100, f), torch.tensor([0.5]), torch.randn(1, 384)),
            [ct.TensorType(name="x_t", shape=(1, 100, f)), ct.TensorType(name="mu_y", shape=(1, 100, f)),
             ct.TensorType(name="t", shape=(1,)), ct.TensorType(name="spk_dec", shape=(1, 384))], models)
        import onnx
        from onnxsim import simplify   # folds the Shape/Gather/Slice chains of the dynamic graph for this exact frame count
        simplified, ok = simplify(onnx.load(f"{onnx_dir}/vocos_spec.fixed.onnx"), overwrite_input_shapes={"mel": [1, 100, f]})
        assert ok, "onnxsim could not validate the simplified vocos graph"
        onnx.save(simplified, f"{onnx_dir}/vocos_spec.{f}.pre.onnx")
        fix_open_clip(f"{onnx_dir}/vocos_spec.{f}.pre.onnx", f"{onnx_dir}/vocos_spec.{f}.onnx")
        paths[f"vocos_{f}"] = convert(f"{onnx_dir}/vocos_spec.{f}.onnx", f"vocos_spec_{f}", (torch.randn(1, 100, f),),
            [ct.TensorType(name="mel", shape=(1, 100, f))], models)
    print("converted:", json.dumps({k: os.path.basename(v) for k, v in paths.items()}))
    if a.convert_only: return
    if sys.platform != "darwin": sys.exit("prediction and compute plans need macOS")
    import onnxruntime as ort
    rng = np.random.default_rng(0)
    report = {"platform": sys.platform, "machine": os.uname().machine, "coremltools": ct.__version__, "parity_relative_error": {}, "latency_ms": {}, "plan": {}}
    # reference = the original INT8 ONNX files through onnxruntime (what the app runs today)
    ref = {n: ort.InferenceSession(f"{onnx_dir}/{n}.onnx", providers=["CPUExecutionProvider"]) for n in ("encoder", "decoder_step", "vocos_spec")}
    toks = rng.integers(1, 42, size=(1, a.tokens)).astype(np.int64); spk = np.array([2], dtype=np.int64)
    units = {"CPU_ONLY": ct.ComputeUnit.CPU_ONLY, "CPU_AND_GPU": ct.ComputeUnit.CPU_AND_GPU,
             "CPU_AND_NE": ct.ComputeUnit.CPU_AND_NE, "ALL": ct.ComputeUnit.ALL}
    def rel(x, y): return round(float(np.linalg.norm(x - y) / max(1e-9, np.linalg.norm(x))), 5)
    enc_ref = ref["encoder"].run(None, {"tokens": toks, "spk_id": spk})
    cases = [("encoder", paths["encoder"], {"tokens": toks.astype(np.int32), "spk_id": spk.astype(np.int32)}, enc_ref)]
    for f in a.frames:
        mu = (rng.standard_normal((1, 100, f)) * 0.5).astype(np.float32); xt = rng.standard_normal((1, 100, f)).astype(np.float32)
        feed = {"x_t": xt, "mu_y": mu, "t": np.array([0.5], dtype=np.float32), "spk_dec": enc_ref[2]}
        cases.append((f"decoder_{f}", paths[f"decoder_{f}"], feed, ref["decoder_step"].run(None, feed)))
        mel = (rng.standard_normal((1, 100, f)) * 0.8).astype(np.float32)
        cases.append((f"vocos_{f}", paths[f"vocos_{f}"], {"mel": mel}, ref["vocos_spec"].run(None, {"mel": mel})))
    for key, path, feed, expected in cases:
        for uname, unit in units.items():
            try:
                m = ct.models.MLModel(path, compute_units=unit)
                names = [o.name for o in m.get_spec().description.output]
                out = m.predict(feed)
                got = [np.asarray(out[n]).reshape(e.shape) for n, e in zip(names, expected)]
                report["parity_relative_error"][f"{key}/{uname}"] = [rel(e, g) for e, g in zip(expected, got)]
                times = []
                for _ in range(a.runs):
                    t = time.perf_counter(); m.predict(feed); times.append((time.perf_counter() - t) * 1000)
                report["latency_ms"][f"{key}/{uname}"] = round(statistics.median(times[1:] or times), 2)
            except Exception as e:
                report["latency_ms"][f"{key}/{uname}"] = f"ERROR {e!r}"[:200]
    # per-operation preferred device according to Core ML's own compute plan (compile-time, hardware dependent)
    try:
        from coremltools.models.compute_plan import MLComputePlan
        for name, path in paths.items():
            plan = MLComputePlan.load_from_path(ct.utils.compile_model(path), compute_units=ct.ComputeUnit.ALL)
            counts = {}
            fn = plan.model_structure.program.functions["main"]
            for op in fn.block.operations:
                if op.operator_name == "const": continue
                usage = plan.get_compute_device_usage_for_mlprogram_operation(op)
                dev = type(usage.preferred_compute_device).__name__ if usage else "none"
                counts[dev] = counts.get(dev, 0) + 1
            report["plan"][name] = counts
    except Exception as e: report["plan"]["error"] = repr(e)[:300]
    path = os.path.join(a.out, "coreml-report.json"); json.dump(report, open(path, "w"), indent=1)
    print(json.dumps(report, indent=1))

if __name__ == "__main__": main()
