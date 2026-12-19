"""Dağıtım paketi taslağı: INT8 ONNX dört grafik + sesler (fp32 ikili) + manifest.json (boyut, SHA-256). Kullanım: 14_package.py <kaynak_paket_dizini> <çıktı_dizini>
Sesler: voices.f32 = [8 ses][4 jeton][512] float32 LE, sıra manifest.voices. Kodek kodlayıcı (72 M) pakete GİRMEZ (yalnız ses klonlama içindir)."""
import sys, json, hashlib, shutil, numpy as np
from common import *
src, dst = Path(sys.argv[1]), Path(sys.argv[2]); dst.mkdir(parents=True, exist_ok=True)
cfg = json.load(open(HF / "config.json")); voices = cfg["voices"]
vt = np.load(src / "voice_tokens.npz")
np.stack([vt[v] for v in voices]).astype("<f4").tofile(dst / "voices.f32")
for f in ["prefix_embed.onnx", "talker.onnx", "tail.onnx", "codec_decoder.onnx"]: shutil.copy(src / f, dst / f)
sil = np.load(src / "silence_frame.npy").tolist()
files = {}
for f in sorted(p.name for p in dst.iterdir() if p.name != "manifest.json"):
    b = (dst / f).read_bytes(); files[f] = {"bytes": len(b), "sha256": hashlib.sha256(b).hexdigest()}
man = {"format": "yazgi-tts-1-onnx-split-v1", "source_model": "erkamk/yazgi-tts-1", "source_revision": "87c89ad84556fb3f1c171f7f88a37ddc0f806b04",
       "source_sha256": {"model.pt": "ba8acbd3831062a5ed8a7bd0822fc21f6c97bbb9c7992df7afd20958a2fd3041", "codec.pt": "34bb58a62d31341a800ec57569036c044bb8882693a4990fa6675c1d0787c70b"},
       "sample_rate": 24000, "frame_rate": 12.5, "samples_per_frame": 1920, "voices": voices, "voice_tokens_shape": [4, 512],
       "silence_frame": sil, "sampling": {"temperature": 0.8, "top_k": 50, "pred_temperature": 0.3, "max_frames": "40 + 2*len(text_ids)"},
       "graphs": {"prefix_embed": "voice_tokens[1,4,512], text_ids[1,L] -> x[1,L+6,512]", "talker": "x, past_k, past_v[12,1,8,P,64] -> h, present_k, present_v (P=0 prefill)",
                  "tail": "h, noise_first[1,2049], noise_rest[15,2048], inv_t, inv_tp -> frame[1,16], eos, next_x[1,1,512]", "codec_decoder": "codes[1,16,T] int64 -> audio[1,T*1920]"},
       "files": files, "total_bytes": sum(v["bytes"] for v in files.values())}
json.dump(man, open(dst / "manifest.json", "w"), indent=1)
print(json.dumps({k: v["bytes"] for k, v in files.items()}), "toplam", man["total_bytes"])
