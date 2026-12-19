"""onnxruntime quantize_dynamic (yalnızca MatMul ağırlıkları, INT8) + FP16 depolama dönüşümü. Girdi: out/onnx_fp32.
Üretilen paketler: onnx_int8 (hepsi INT8), onnx_int8_lm (yalnız konuşmacı+tahminci INT8, kodek fp32), onnx_fp16 (boyut ölçümü)."""
import shutil, sys, onnx
from onnxruntime.quantization import quantize_dynamic, QuantType
from common import *
src = OUT / "onnx_fp32"
from onnxruntime.quantization.shape_inference import quant_pre_process
PRE = OUT / "onnx_fp32_pre"; PRE.mkdir(exist_ok=True)
for f in ["prefix_embed.onnx", "talker.onnx", "tail.onnx", "codec_decoder.onnx"]:   # Identity/yedek kopyaları sadeleştir (aksi halde tail.onnx'te fp32 kopyalar kalıyor)
    quant_pre_process(str(src / f), str(PRE / f), skip_symbolic_shape=True)
def quant(name, dst, per_channel=False):
    quantize_dynamic(PRE / name, dst / name, weight_type=QuantType.QInt8, per_channel=per_channel, op_types_to_quantize=["MatMul"])
def pack(label, quantize, per_channel=False):
    dst = OUT / label; dst.mkdir(exist_ok=True)
    for f in ["prefix_embed.onnx", "talker.onnx", "tail.onnx", "codec_decoder.onnx"]:
        if f in quantize: quant(f, dst, per_channel)
        else: shutil.copy(src / f, dst / f)
    for f in ["voice_tokens.npz", "silence_frame.npy"]: shutil.copy(src / f, dst / f)
    print(label, {f: round(sizeof_mb(dst / f), 1) for f in ["talker.onnx", "tail.onnx", "codec_decoder.onnx"]}, "toplam %.1f MB" % sum(sizeof_mb(dst / f) for f in ["prefix_embed.onnx","talker.onnx","tail.onnx","codec_decoder.onnx"]))
pack("onnx_int8", ["talker.onnx", "tail.onnx", "codec_decoder.onnx"])
pack("onnx_int8_lm", ["talker.onnx", "tail.onnx"])
pack("onnx_int8pc_lm", ["talker.onnx", "tail.onnx"], per_channel=True)
# FP16 depolama (ağırlıklar fp16, G/Ç fp32): indirme boyutu / Core ML FP16 ile karşılaştırma için
from onnxconverter_common import float16
dst = OUT / "onnx_fp16"; dst.mkdir(exist_ok=True)
for f in ["prefix_embed.onnx", "talker.onnx", "tail.onnx", "codec_decoder.onnx"]:
    m = onnx.load(src / f); m16 = float16.convert_float_to_float16(m, keep_io_types=True); onnx.save(m16, dst / f)
for f in ["voice_tokens.npz", "silence_frame.npy"]: shutil.copy(src / f, dst / f)
print("onnx_fp16", {f: round(sizeof_mb(dst / f), 1) for f in ["talker.onnx", "tail.onnx", "codec_decoder.onnx"]})
