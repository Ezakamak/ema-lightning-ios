"""Altın çıktılar: Yazgı'nın Python ön ucu (yazgi_tts.frontend + text, normalizer-tr 0.7.0 "preserve") ->
tests/fixtures/yazgi-frontend-golden.json. Swift portu (YazgiFrontend) EMANativeCoreTests'te bununla karşılaştırılır.
Kullanım: YAZGI_WORK=... python 15_frontend_golden.py <depo_kökü>"""
import sys, json, types
from pathlib import Path
from common import HF
if "yazgi_tts" not in sys.modules:   # paket __init__'i torch içe aktarır; yalnız ön uç modüllerini yükle
    p = types.ModuleType("yazgi_tts"); p.__path__ = [str(HF / "yazgi_tts")]; sys.modules["yazgi_tts"] = p
from yazgi_tts.frontend import before, after, normalize, chunks
from yazgi_tts.text import encode
from yazgi_tts.turkish_text import number_words, digits_words
root = Path(sys.argv[1])
corpus = [l for l in (root / "tests/fixtures/normalizer-parity-corpus.txt").read_text("utf8").split("\n") if l]
corpus += json.load(open(Path(__file__).with_name("eval_texts.json"), encoding="utf8"))
corpus += ["KVKK'ya göre 04.12.2008 tarihinde saat 14:30'da 0532 123 45 67 numarasını aradım.", "HDMI 2.1 ve 65W şarj, 5000 mAh pil, 128 GB.",
           "L beden tişört, XL boy ceket.", "3. kat, 5-7 Mart arası, ₺1.250,50 ödendi.", "Wi-Fi şifresi A1 B2; ODTÜ'de NATO toplantısı.",
           "12345678901234567890 numaralı kod.", "x" * 20 + ", " + ("çok uzun bir cümle, " * 30) + "bitti.", "   ", "Merhaba!  Nasılsın?\nİyiyim… Sen?"]
cases = []
for text in corpus:
    try:
        spoken = normalize(text)
    except Exception as e:
        spoken = "<<ERR %s>>" % type(e).__name__
    parts = chunks(spoken) if not spoken.startswith("<<ERR") else []
    cases.append({"text": text, "before": before(text), "spoken": spoken, "chunks": parts, "ids": [encode(c) for c in parts]})
afters = [{"text": t, "after": after(t)} for t in ["KDV'si 18", "ANKARA'da WiFi", "TÜBİTAK 3'te", "a/b & c + d", "ÇĞŞ ve İÜÖ"]]
numbers = {str(n): " ".join(number_words(n)) for n in [0, 1, 10, 11, 100, 101, 999, 1000, 1001, 2026, 10000, 100000, 1000000, 1001001, 999999999999, 10**15 + 7]}
zeros = {d: digits_words(d) for d in ["0", "00", "0850", "05", "0000"]}
out = root / "tests/fixtures/yazgi-frontend-golden.json"
json.dump({"source": "erkamk/yazgi-tts-1@87c89ad84556fb3f1c171f7f88a37ddc0f806b04, normalizer-tr 0.7.0 preserve",
           "cases": cases, "after": afters, "numbers": numbers, "digits": zeros}, open(out, "w", encoding="utf8"), ensure_ascii=False, indent=0)
print(len(cases), "durum ->", out)
