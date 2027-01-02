"""Writes the two small graph files of Neo Axion Nano that are part of the app (App/Resources/EMA/alt/neo). They hold the network's structure; every large
weight is "external data: model.safetensors, from byte x, y bytes", so the weights are the publisher's own file, unchanged and never copied.
usage: build_neo_graphs.py <folder of the pinned model> <out folder>"""
import json, os, struct, subprocess, sys, tempfile, numpy as np, onnx
from onnx import TensorProto, helper, numpy_helper
model, out = os.path.abspath(sys.argv[1]), os.path.abspath(sys.argv[2]); os.makedirs(out, exist_ok=True); HERE = os.path.dirname(os.path.abspath(__file__))
raw = open(model + "/model.safetensors", "rb").read(); n = struct.unpack("<Q", raw[:8])[0]; head = json.loads(raw[8:8 + n]); known = {}
for name, t in head.items():
    if name == "__metadata__" or t["dtype"] != "F32": continue
    a, b = t["data_offsets"]; x = np.frombuffer(raw, np.float32, (b - a) // 4, 8 + n + a).reshape(t["shape"]); known.setdefault(x.tobytes(), (8 + n + a, b - a, None))
    if x.ndim == 2: known.setdefault(x.T.tobytes(), (8 + n + a, b - a, list(x.shape)))
with tempfile.TemporaryDirectory() as t:
    subprocess.run([sys.executable, HERE + "/export_neo.py", model, t], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    for g in ("front", "back"):
        m = onnx.load(f"{t}/{g}.onnx"); keep, turns, inside = [], [], 0
        for i in m.graph.initializer:
            x = numpy_helper.to_array(i)
            if x.nbytes < 256 or x.dtype != np.float32: keep.append(i); continue
            if x.tobytes() not in known: inside += x.nbytes; keep.append(i); continue
            at, size, turned = known[x.tobytes()]; e = TensorProto(name=i.name + ("_file" if turned else ""), data_type=TensorProto.FLOAT, dims=turned or i.dims, data_location=TensorProto.EXTERNAL)
            for k, v in (("location", "model.safetensors"), ("offset", str(at)), ("length", str(size))): e.external_data.add(key=k, value=v)
            keep.append(e)
            if turned: turns.append(helper.make_node("Transpose", [e.name], [i.name], perm=[1, 0]))
        del m.graph.initializer[:]; m.graph.initializer.extend(keep); nodes = turns + list(m.graph.node); del m.graph.node[:]; m.graph.node.extend(nodes); del m.graph.value_info[:]; m.producer_version = ""; del m.metadata_props[:]
        for node in m.graph.node: del node.metadata_props[:]; node.doc_string = ""
        for f in m.functions: del f.metadata_props[:]
        open(f"{out}/{g}.onnx", "wb").write(m.SerializeToString(deterministic=True)); print(g, os.path.getsize(f"{out}/{g}.onnx"), "bytes, weights not in the file of the publisher:", inside, "turned:", len(turns))
