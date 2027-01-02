"""Weight formats of one ONNX graph: fp32 (half-precision weights written out), fp16 (stored as halves, computed in fp32), int8 (matrix products and embeddings).
usage: convert.py in.onnx out.onnx fp32|fp16|int8|int8pc"""
import sys, numpy as np, onnx
from onnx import TensorProto, helper, numpy_helper

def widen(m):
    """Initializer(half) -> Cast(float) becomes one float initializer, so the file can be mapped and quantized."""
    g = m.graph; half = {i.name: i for i in g.initializer if i.data_type == TensorProto.FLOAT16}; gone, new = [], []
    for n in g.node:
        if n.op_type == "Cast" and n.input[0] in half and n.attribute[0].i == TensorProto.FLOAT:
            new.append(numpy_helper.from_array(numpy_helper.to_array(half[n.input[0]]).astype(np.float32), n.output[0])); gone.append(n)
    for n in gone: g.node.remove(n)
    used = {x for n in g.node for x in n.input}; keep = [i for i in g.initializer if i.name in used] + new
    del g.initializer[:]; g.initializer.extend(keep); return m

def halve(m, least=1024):
    g = m.graph; kept, casts = [], []
    for i in g.initializer:
        a = numpy_helper.to_array(i)
        if i.data_type == TensorProto.FLOAT and a.size >= least:
            kept.append(numpy_helper.from_array(a.astype(np.float16), i.name + "__half")); casts.append(helper.make_node("Cast", [i.name + "__half"], [i.name], to=TensorProto.FLOAT))
        else: kept.append(i)
    del g.initializer[:]; g.initializer.extend(kept); nodes = casts + list(g.node); del g.node[:]; g.node.extend(nodes); return m

def quantize(m, per_channel, exclude=()):
    import os, tempfile
    from onnxruntime.quantization import quantize_dynamic, QuantType
    from onnxruntime.quantization.shape_inference import quant_pre_process
    with tempfile.TemporaryDirectory() as t:
        onnx.save(m, t + "/a.onnx")
        # Folds constants and turns MatMul weights behind Identity or Transpose nodes into plain initializers; otherwise a float copy stays in the file.
        quant_pre_process(t + "/a.onnx", t + "/b.onnx", skip_symbolic_shape=True)
        quantize_dynamic(t + "/b.onnx", t + "/c.onnx", weight_type=QuantType.QInt8, per_channel=per_channel, nodes_to_exclude=list(exclude), op_types_to_quantize=["MatMul", "Gemm", "Gather"],
            extra_options={"DefaultTensorType": TensorProto.FLOAT})
        m = onnx.load(t + "/c.onnx"); used = {x for n in m.graph.node for x in n.input}; keep = [i for i in m.graph.initializer if i.name in used]; del m.graph.initializer[:]; m.graph.initializer.extend(keep); return m

if __name__ == "__main__":
    src, dst, kind = sys.argv[1:]; m = widen(onnx.load(src))
    m = {"fp32": lambda: m, "fp16": lambda: halve(m), "int8": lambda: quantize(m, False), "int8pc": lambda: quantize(m, True)}[kind](); del m.graph.value_info[:]
    onnx.save(m, dst); print(dst.split("/")[-2:], m.ByteSize())
