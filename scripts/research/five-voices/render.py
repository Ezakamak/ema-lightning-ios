"""usage: render.py OUT label model [key=value ...]  -> OUT/label/NN.wav and OUT/label/info.json. Keys: threads, variant, steps, cfg, style, emotion, files=role:path,role:path"""
import sys, json, os, time, resource, soundfile as sf, numpy as np
import frontends
out, label, model, *rest = sys.argv[1:]; kw = dict(r.split("=", 1) for r in rest); say = {k: kw.pop(k) for k in ("style", "emotion", "voice") if k in kw}
for k in ("threads", "steps"): kw.update({k: int(kw[k])} if k in kw else {})
if "cfg" in kw: kw["cfg"] = float(kw["cfg"])
if "files" in kw: kw["files"] = dict(x.split(":", 1) for x in kw["files"].split(","))
texts = json.load(open(os.path.dirname(os.path.abspath(__file__)) + "/texts.json"))["quality"]
say.update({"cfg": kw.pop("cfg")} if model == "ahenk" and "cfg" in kw else {})
t = time.perf_counter(); v = frontends.make(model, **kw); load = time.perf_counter() - t; os.makedirs(f"{out}/{label}", exist_ok=True); rows = []
v.say("Merhaba.", **say)
for i, x in enumerate(texts):
    c = time.process_time(); a, read = v.say(x, **say); c = time.process_time() - c; sf.write(f"{out}/{label}/{i:02}.wav", np.clip(a, -1, 1), v.sr); rows.append(dict(read=read, seconds=len(a) / v.sr, first=v.clock[0], total=v.clock[1], cpu=c, peak=float(np.abs(a).max()), rms=float(np.sqrt((a ** 2).mean()))))
s = sum(r["seconds"] for r in rows); info = dict(label=label, rtf=sum(r["total"] for r in rows) / s, cpu_per_second=sum(r["cpu"] for r in rows) / s, load=load, seconds=s, rss_mb=resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024, rows=rows); json.dump(info, open(f"{out}/{label}/info.json", "w"), ensure_ascii=False, indent=1)
print(label, "rtf %.3f cpu %.3f load %.2f s audio %.1f s" % (info["rtf"], info["cpu_per_second"], load, s))
