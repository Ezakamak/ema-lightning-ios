"""Ortak yardımcılar. Çalışma dizini YAZGI_WORK (varsayılan: ./work); HF dosyaları YAZGI_HF (model.pt, codec.pt, voices/, yazgi_tts/)."""
import os, sys, resource, time
from pathlib import Path

WORK = Path(os.environ.get("YAZGI_WORK", "work")).resolve()
HF = Path(os.environ.get("YAZGI_HF", WORK / "hf")).resolve()
OUT = WORK / "out"
OUT.mkdir(parents=True, exist_ok=True)
sys.path.insert(0, str(HF))  # yazgi_tts paketi (model deposundan indirilen kaynak)

def peak_rss_mb():
    return resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024

def cur_rss_mb():
    for l in open("/proc/self/status"):
        if l.startswith("VmRSS"):
            return int(l.split()[1]) / 1024

def sizeof_mb(p):
    p = Path(p)
    if p.is_dir():
        return sum(f.stat().st_size for f in p.rglob("*") if f.is_file()) / 1e6
    return p.stat().st_size / 1e6

def load_torch():
    import torch
    from yazgi_tts.model import TTS, TTSConfig
    from yazgi_tts.codec import Codec, CodecConfig
    st = torch.load(HF / "model.pt", map_location="cpu", weights_only=True)
    model = TTS(TTSConfig(**st["config"])).eval(); model.load_state_dict(st["model"])
    st2 = torch.load(HF / "codec.pt", map_location="cpu", weights_only=True)
    codec = Codec(CodecConfig(**st2["config"])).eval(); codec.load_state_dict(st2["codec"])
    return model, codec, st, st2

def load_voice(name):
    import numpy as np, torch
    z = np.load(HF / "voices" / f"{name}.npz")
    return torch.from_numpy(z["codes"].astype("int64")), torch.from_numpy(z["spk"]).float()
