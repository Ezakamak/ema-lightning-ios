"""ORT oturum seçeneklerinin bellek etkisi (yükleme sonrası RSS ve üretim tepesi). Kullanım: 08_memory.py <dir> <opt:all|basic|disable> <arena:0|1> [threads]"""
import sys, numpy as np
from common import *
rss0 = cur_rss_mb()
import onnxruntime as ort
from ort_tts import OrtYazgi
import ort_tts
d, opt, arena = sys.argv[1], sys.argv[2], sys.argv[3] == "1"; thr = int(sys.argv[4]) if len(sys.argv) > 4 else 4
rss_imp = cur_rss_mb()
O = {"all": ort.GraphOptimizationLevel.ORT_ENABLE_ALL, "basic": ort.GraphOptimizationLevel.ORT_ENABLE_BASIC, "disable": ort.GraphOptimizationLevel.ORT_DISABLE_ALL}[opt]
# arena seçeneğini OrtYazgi içinde yönetmek için SessionOptions'ı yamala
orig = ort.SessionOptions
class SO(orig):
    def __init__(s):
        super().__init__(); s.enable_cpu_mem_arena = arena; s.enable_mem_pattern = arena
ort.SessionOptions = SO
ort_tts.ort.SessionOptions = SO
m = OrtYazgi(d, threads=thr, opt=O); rss_load = cur_rss_mb()
a = m.say("Bugün İstanbul'da hava parçalı bulutlu, sıcaklık 18 derece civarında. Akşam saatlerinde rüzgâr hızlanacak.", seed=0)
print(f"{Path(d).name} opt={opt} arena={arena}: import sonrası {rss_imp:.0f} MB | yükleme sonrası {rss_load:.0f} MB (modeller ≈ +{rss_load-rss_imp:.0f}) | üretim tepe {peak_rss_mb():.0f} MB | ses {len(a)/24000:.1f}s")
