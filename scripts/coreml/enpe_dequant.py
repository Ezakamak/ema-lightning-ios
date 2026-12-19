import onnx, numpy as np, sys
from onnx import numpy_helper as nh, helper, TensorProto

def dequantize(src, dst):
    m = onnx.load(src); g = m.graph
    init = {i.name: i for i in g.initializer}
    prod = {o: n for n in g.node for o in n.output}
    cons = {}
    for n in g.node:
        for i in n.input: cons.setdefault(i, []).append(n)
    remove, add = set(), []
    new_init = []
    count = 0
    for n in list(g.node):
        if n.op_type != "MatMulInteger": continue
        xq, wq, xzp, wzp = n.input
        dql = prod[xq]; assert dql.op_type == "DynamicQuantizeLinear"
        x = dql.input[0]
        wscale_name = wq.replace("_quantized", "_scale")
        W = nh.to_array(init[wq]).astype(np.float32)
        zp = nh.to_array(init[wzp]).astype(np.float32)
        sc = nh.to_array(init[wscale_name]).astype(np.float32)
        Wf = ((W - zp) * sc).astype(np.float32)
        wname = wq.replace("_quantized", "_fp32")
        new_init.append(nh.from_array(Wf, wname))
        # chain: MatMulInteger -> Cast -> Mul(cast, scales_mul)
        cast = cons[n.output[0]][0]; assert cast.op_type == "Cast"
        mul = cons[cast.output[0]][0]; assert mul.op_type == "Mul"
        out = mul.output[0]
        # scale-mul producer (Mul of x scale and w scale) is only used here
        sm = prod[[i for i in mul.input if i != cast.output[0]][0]]
        add.append(helper.make_node("MatMul", [x, wname], [out], name=n.name + "_fp"))
        for r in (n, cast, mul, sm, dql): remove.add(id(r))
        count += 1
    nodes = [n for n in g.node if id(n) not in remove] + add
    # topological order: simplest is to let onnx sort via helper
    g.ClearField("node"); g.node.extend(nodes)
    # drop unused initializers
    g.initializer.extend(new_init)
    used = {i for n in g.node for i in n.input}
    keep = [i for i in g.initializer if i.name in used]
    g.ClearField("initializer"); g.initializer.extend(keep)
    # topo sort
    avail = {i.name for i in g.initializer} | {i.name for i in g.input}
    pending = list(g.node); ordered = []
    while pending:
        progressed = False
        for n in list(pending):
            if all((i == "" or i in avail) for i in n.input):
                ordered.append(n); avail.update(n.output); pending.remove(n); progressed = True
        assert progressed, "cycle or missing input"
    g.ClearField("node"); g.node.extend(ordered)
    onnx.checker.check_model(m)
    onnx.save(m, dst)
    print(src, "->", dst, "replaced", count)

if __name__ == "__main__":
    dequantize(sys.argv[1], sys.argv[2])


def fix_open_clip(src, dst):
    """vocos_spec.onnx has Clip(x, min='', max=c). Converters reject the empty optional input (and onnx-simplifier turns a Min back into
    a Clip), so it is written with plain operators: min(x, c) = x - relu(x - c). Identical for every finite x."""
    import onnx
    from onnx import helper
    m = onnx.load(src)
    nodes = []
    for n in m.graph.node:
        if n.op_type == "Clip" and len(n.input) == 3 and n.input[1] == "":
            d, r = n.name + "_d", n.name + "_r"
            nodes += [helper.make_node("Sub", [n.input[0], n.input[2]], [d], name=n.name + "_sub"),
                      helper.make_node("Relu", [d], [r], name=n.name + "_relu"),
                      helper.make_node("Sub", [n.input[0], r], list(n.output), name=n.name + "_out")]
        else:
            nodes.append(n)
    del m.graph.node[:]; m.graph.node.extend(nodes)
    onnx.checker.check_model(m)
    onnx.save(m, dst)
