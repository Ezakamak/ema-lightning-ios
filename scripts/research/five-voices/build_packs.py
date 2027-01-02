"""Smaller or memory-friendlier variants of four packs, for measurements. The app does NOT use them: it loads the publishers' own files.
usage: build_packs.py <out>   (VOICES_SRC as in README.md). Everything is deterministic; `<out>/<pack>.json` lists size and SHA-256 of each file."""
import hashlib, json, os, shutil, subprocess, sys, onnx
import convert
SRC = os.environ["VOICES_SRC"]; HERE = os.path.dirname(os.path.abspath(__file__)); OUT = os.path.abspath(sys.argv[1])
def folder(n): d = f"{OUT}/{n}"; shutil.rmtree(d, ignore_errors=True); os.makedirs(d); return d
def save(m, p): del m.graph.value_info[:]; m.producer_version = ""; m.doc_string = ""; open(p, "wb").write(m.SerializeToString(deterministic=True))
def manifest(name, source, revision, d):
    files = [dict(name=f, bytes=os.path.getsize(f"{d}/{f}"), sha256=hashlib.sha256(open(f"{d}/{f}", "rb").read()).hexdigest()) for f in sorted(os.listdir(d))]
    json.dump(dict(source_model=source, source_revision=revision, files=files), open(f"{OUT}/{name}.json", "w"), indent=1); print(name, sum(f["bytes"] for f in files), [(f["name"], f["bytes"]) for f in files])

# Seda: BERT with 8-bit matrix products and word table, the convolution networks unchanged; the encoder also says how long each symbol lasts.
d, s = folder("seda"), f"{SRC}/m/seda"; shutil.copy(s + "/config.json", d)
v = json.load(open(s + "/tokenizer.json"))["model"]["vocab"]; words = sorted(v, key=v.get); assert [v[w] for w in words] == list(range(len(words))) and not any("\n" in w for w in words); open(d + "/vocab.txt", "w").write("\n".join(words))
b = convert.quantize(onnx.load(s + "/bert.onnx"), True)
for n in b.graph.node:                                        # the features were rounded to half precision in training; sedalib rounds them outside of the graph
    for i, o in enumerate(n.output): n.output[i] = "exact" if o == "hidden" else o
b.graph.node.extend([onnx.helper.make_node("Cast", ["exact"], ["half"], to=onnx.TensorProto.FLOAT16), onnx.helper.make_node("Cast", ["half"], ["hidden"], to=onnx.TensorProto.FLOAT)]); save(b, d + "/bert.onnx")
m = onnx.load(s + "/encoder.onnx"); ceil = [n for n in m.graph.node if n.op_type == "Ceil"]; assert len(ceil) == 1
m.graph.node.append(onnx.helper.make_node("Identity", [ceil[0].output[0]], ["durations"])); m.graph.output.append(onnx.helper.make_tensor_value_info("durations", onnx.TensorProto.FLOAT, [1, 1, None])); save(m, d + "/encoder.onnx")
shutil.copy(s + "/decoder.onnx", d); manifest("seda", "atasoglu/seda-tts-v0.1", "2c83ccb242af28cf35c4c908e6d92faedcbdb908", d)

# Neo: exported from PyTorch in full precision. With 8-bit weights the prosody network made every sentence a third longer.
d = folder("neo"); subprocess.run([sys.executable, HERE + "/export_neo.py", SRC + "/m/neo", d], check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
for f in ("front.onnx", "back.onnx"): save(onnx.load(f"{d}/{f}"), f"{d}/{f}")
c = json.load(open(SRC + "/m/neo/config.json")); a = c["ayar"]
json.dump(dict(version=1, name="Neo Axion Nano", attribution=c["atif"], license=c["lisans"], sample_rate=c["sr"], hop=c["nc"]["HOP"], styles=c["stiller"], duration_temperature=a["T_SURE"], prosody_temperature=a["T_PERDE"], minimum_sound=a["MIN_FONEM"],
    minimum_other=a["MIN_DIGER"], pitch_smoothing=c["nc"]["SIG_F0"], energy_smoothing=c["nc"]["SIG_EN"], sentence_pause=0.3, paragraph_pause=0.6, gain=[1.0, 0.9, 0.92]), open(d + "/config.json", "w"), ensure_ascii=False, indent=1)
for f in ("LICENSE", "ATIF.md", "NOTICE"): shutil.copy(f"{SRC}/m/neo/{f}", d)          # the licence has to travel with the weights
manifest("neo", "northeasterlyone/neo-axion-nano", "5142c41785d5c8ab9d05356098ebbf81c75b2ec0", d)

# Okur: the same weights, written as 32-bit numbers, so that they stay in the file instead of being unpacked into memory.
d, s = folder("okur"), f"{SRC}/m/okur/onnx"; c = json.load(open(s + "/config.json"))
for g in ("text", "sample", "decoder"): save(convert.widen(onnx.load(f"{s}/{c['files'][g]}")), f"{d}/{g}.onnx")
c["files"] = {g: g + ".onnx" for g in ("text", "sample", "decoder")}; del c["bytes"]; json.dump(c, open(d + "/config.json", "w"), ensure_ascii=False, indent=1); manifest("okur", "ahakan/okur-tts", "0c1ae1a9c5e7bcaa46bdff732bc7182c9ae7bd70", d)

# Enpe Studio: weights stored as half-precision numbers and computed in full precision. The vocoder is Turbo6's file, byte for byte.
d, s = folder("studio"), f"{SRC}/m/enpe/onnx_studio"; shutil.copy(s + "/config.json", d); shutil.copy(s + "/vocos_spec.onnx", d)
for f in ("encoder.onnx", "decoder_step.onnx"): save(convert.halve(onnx.load(f"{s}/{f}")), f"{d}/{f}")
manifest("studio", "Enpeai/enpe-ai-tts", "45d601afa3b88f06445a4f0d43e14d9b0d096eae", d)
