"""PyTorch -> Core ML (mlprogram, FP16) dönüşüm denemesi. Linux'ta Core ML ÇALIŞTIRILAMAZ: yalnızca dönüşüm başarısı, op listesi ve paket boyutu ölçülür;
sayısal doğruluk ONNX/PyTorch ile (04_parity_onnx.py) doğrulanır, Core ML çıktısı cihazda/macOS'ta doğrulanmalıdır."""
import sys, traceback, json, collections, numpy as np, torch, coremltools as ct
from common import *
from modules import *
torch.manual_seed(0)
model, codec, _, _ = load_torch()
D = OUT / "coreml"; D.mkdir(exist_ok=True)
res = {"coremltools": ct.__version__, "torch": torch.__version__}
def try_convert(name, mod, example, inputs, target=ct.target.iOS17, precision=ct.precision.FLOAT16, quant=None):
    try:
        with torch.no_grad(): tr = torch.jit.trace(mod, example, check_trace=False)
        ml = ct.convert(tr, inputs=inputs, convert_to="mlprogram", minimum_deployment_target=target,
                        compute_precision=precision, compute_units=ct.ComputeUnit.ALL)
        if quant == "int8":
            import coremltools.optimize.coreml as cto
            cfg = cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel"))
            ml = cto.linear_quantize_weights(ml, cfg)
        path = D / f"{name}.mlpackage"; ml.save(str(path))
        ops = collections.Counter(op.op_type for f in ml._mil_program.functions.values() for op in f.operations) if hasattr(ml, "_mil_program") and ml._mil_program else {}
        res[name] = dict(ok=True, size_mb=round(sizeof_mb(path), 1), n_ops=sum(ops.values()), top_ops=dict(ops.most_common(8)))
    except Exception as e:
        res[name] = dict(ok=False, error=f"{type(e).__name__}: {str(e)[:600]}")
        traceback.print_exc(limit=2)
    print(name, json.dumps(res[name])[:700], flush=True)

codes, spk = load_voice("male-01")
with torch.no_grad():
    vt = (model.voice(codes[None], torch.ones(1, codes.shape[0], dtype=torch.bool)) + model.spk(spk[None]).view(1, 4, 512))
ids = torch.randint(2, 40, (1, 30))
which = sys.argv[1:] or ["codec", "tail", "talker_step", "talker_prefill", "prefix"]
if "codec" in which:   # kodek çözücü: 50 kare (4 sn) sabit, ve 1..200 esnek
    c = torch.randint(0, 2048, (1, 16, 50)).int()
    class CD(torch.nn.Module):
        def __init__(s): super().__init__(); s.m = CodecDecoder(codec)
        def forward(s, codes): return s.m(codes.long())
    try_convert("codec_decoder_T50", CD().eval(), (c,), [ct.TensorType("codes", shape=(1, 16, 50), dtype=np.int32)])
    try_convert("codec_decoder_flex", CD().eval(), (c,), [ct.TensorType("codes", shape=(1, 16, ct.RangeDim(4, 250, default=50)), dtype=np.int32)])
if "tail" in which:
    class TL(torch.nn.Module):
        def __init__(s): super().__init__(); s.m = Tail(model)
        def forward(s, h, nf, nr, it, itp): return s.m(h, nf, nr, it[0], itp[0])
    ex = (torch.randn(1, 512), torch.zeros(1, 2049), torch.zeros(15, 2048), torch.ones(1), torch.ones(1))
    try_convert("tail", TL().eval(), ex, [ct.TensorType("h", shape=(1, 512)), ct.TensorType("noise_first", shape=(1, 2049)), ct.TensorType("noise_rest", shape=(15, 2048)), ct.TensorType("inv_t", shape=(1,)), ct.TensorType("inv_tp", shape=(1,))])
if "talker_step" in which:   # t=1, geçmiş uzunluğu esnek
    P = 80; x1 = torch.randn(1, 1, 512); pk = torch.randn(12, 1, 8, P, 64)
    try_convert("talker_step", Talker(model).eval(), (x1, pk, pk.clone()), [ct.TensorType("x", shape=(1, 1, 512)),
        ct.TensorType("past_k", shape=(12, 1, 8, ct.RangeDim(1, 1024, default=P), 64)), ct.TensorType("past_v", shape=(12, 1, 8, ct.RangeDim(1, 1024, default=P), 64))])
if "talker_prefill" in which:   # t esnek, geçmiş yok (P=0 sabit)
    class TP(torch.nn.Module):
        def __init__(s): super().__init__(); s.m = Talker(model)
        def forward(s, x): z = torch.zeros(12, 1, 8, 0, 64); return s.m(x, z, z)
    x = PrefixEmbed(model)(vt, ids)
    try_convert("talker_prefill", TP().eval(), (x,), [ct.TensorType("x", shape=(1, ct.RangeDim(8, 400, default=x.shape[1]), 512))])
if "prefix" in which:
    class PX(torch.nn.Module):
        def __init__(s): super().__init__(); s.m = PrefixEmbed(model)
        def forward(s, v, i): return s.m(v, i.long())
    try_convert("prefix_embed", PX().eval(), (vt, ids.int()), [ct.TensorType("voice_tokens", shape=(1, 4, 512)), ct.TensorType("text_ids", shape=(1, ct.RangeDim(1, 400, default=30)), dtype=np.int32)])
json.dump(res, open(OUT / ("coreml_attempt_%s.json" % "_".join(which)), "w"), indent=1)
