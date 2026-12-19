"""Core ML paketleme: (a) talker_prefill+talker_step tek mlpackage'ta çok işlevli (ağırlıklar tekilleştirilir, iOS 18+), (b) INT8 doğrusal ağırlık nicemleme (per-channel) ve 6 bit paletleme boyutları.
Linux'ta çalıştırılamaz; yalnızca üretim ve boyut."""
import json, coremltools as ct, coremltools.optimize.coreml as cto
from common import *
D = OUT / "coreml"; res = {}
# (a) çok işlevli birleştirme
try:
    desc = ct.utils.MultiFunctionDescriptor()
    desc.add_function(str(D / "talker_prefill.mlpackage"), "main", "prefill")
    desc.add_function(str(D / "talker_step.mlpackage"), "main", "step")
    desc.default_function_name = "step"
    ct.utils.save_multifunction(desc, str(D / "talker_multi.mlpackage"))
    res["talker_multifunction_fp16_mb"] = round(sizeof_mb(D / "talker_multi.mlpackage"), 1)
except Exception as e:
    res["talker_multifunction_error"] = f"{type(e).__name__}: {str(e)[:400]}"
# (b) nicemleme
for name in ["talker_step", "tail", "codec_decoder_T50"]:
    m = ct.models.MLModel(str(D / f"{name}.mlpackage"), skip_model_load=True)
    try:
        q8 = cto.linear_quantize_weights(m, cto.OptimizationConfig(global_config=cto.OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8", granularity="per_channel")))
        q8.save(str(D / f"{name}_int8.mlpackage")); res[f"{name}_int8_mb"] = round(sizeof_mb(D / f"{name}_int8.mlpackage"), 1)
    except Exception as e: res[f"{name}_int8_error"] = f"{type(e).__name__}: {str(e)[:300]}"
    try:
        p6 = cto.palettize_weights(m, cto.OptimizationConfig(global_config=cto.OpPalettizerConfig(mode="kmeans", nbits=6)))
        p6.save(str(D / f"{name}_pal6.mlpackage")); res[f"{name}_pal6_mb"] = round(sizeof_mb(D / f"{name}_pal6.mlpackage"), 1)
    except Exception as e: res[f"{name}_pal6_error"] = f"{type(e).__name__}: {str(e)[:300]}"
    res[f"{name}_fp16_mb"] = round(sizeof_mb(D / f"{name}.mlpackage"), 1)
print(json.dumps(res, indent=1)); json.dump(res, open(OUT / "coreml_pack.json", "w"), indent=1)
