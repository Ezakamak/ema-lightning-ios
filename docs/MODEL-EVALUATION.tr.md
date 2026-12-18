# Ek ses / yeni model değerlendirmesi (2026-12-18)

Kaynak: Hugging Face model sayfaları, README ve dosya listeleri (resmî sayfalar, 2026-12-18'de okundu; dosya boyutları LFS meta verisinden).
**Aşağıdaki ilk tablolar yalnızca kart/README okumasına dayanır. Supertonic-3 için Linux x86 üzerinde çevrimdışı ölçüm "Ölçümler" bölümünde ayrıca verilmiştir (cihaz ölçümü değildir). Kalite (Türkçe telaffuz) hiçbir model için dinlenmedi; pil ölçülmedi.**

| | Trendyol/Trendyol-TTS | emrekoc/trendyol-tts-mlx | thelamapi/neuvoice |
| --- | --- | --- | --- |
| Ne olduğu | VoxCPM2 (openbmb) tabanlı Türkçe TTS; LoRA birleştirilmiş, "research-oriented release" | Yukarıdakinin Apple Silicon/MLX portu (ağırlıklar; kod ayrı depoda) | ONNX tabanlı çok dilli TTS; README: "(supertonic-3) Modified by Lamapi" → **Supertonic-3 türevi iddiası README ile doğrulandı**; `Supertone/supertonic-3` sayfası da var |
| Lisans (kart) | MIT | Apache-2.0 | OpenRAIL (kullanım kısıtlı; alt kullanıcılara aktarılması gereken kısıtlar). Üst model Supertonic-3 de `openrail` |
| Uygulamada yeniden dağıtım | Taban VoxCPM2 lisansı bu oturumda **doğrulanmadı**; eğitim verisi "özel Türkçe ses veri seti" (hak durumu belgelenmemiş) | Tabanı aynı; lisans etiketi MIT'ten farklı → tutarlılık doğrulanmalı | OpenRAIL kısıtları ve Supertonic-3 şartları hukuken incelenmeden gömülemez; ücretsiz/reklamsız hedefle çelişmez ama kısıt metni uygulama lisansına eklenmeli |
| Boyut | `model.safetensors` 4,58 GB + `audiovae.pth` 377 MB (≈5,1 GB) | ≈9,34 GB (9,16 GB katmanlar + 183 MB AudioVAE) | ONNX ≈402 MB (vector_estimator 256,5 MB, vocoder 101,4 MB, text_encoder 36,4 MB, duration 3,7 MB) + 12 ses stili (küçük JSON) |
| iOS'ta gerçek çalışma yolu | **Yok.** PyTorch/GPU'lu ortam bekleniyor; iOS dönüştürücü/çalışma zamanı yok | **Yok (iPhone için).** MLX Python çalışma zamanı, `--device mps`, Mac örneği; README "yalnızca metin, akış yok". Mac'te çalışması iPhone desteği sayılmaz | **Olası:** ONNX Runtime zaten uygulamada (C API). Ama README'deki ardışık düzen (tokenizer `unicode_indexer`, süre tahmini, akış-eşleme adımları, vocoder, parçalara bölme) Swift/C++'ta yeniden yazılmalı; üretilen sürümün iOS'ta doğrulanması gerekir |
| Türkçe kalitesi | Dinlenmedi. README "manuel dinleme" der; nesnel metrik sunulmamış | Dinlenmedi | Dinlenmedi; Türkçe (`tr`) desteklenen diller listesinde. README örneklerinde Türkçe örnek var |
| Kadın/erkek anlatıcı | Tek eğitim sesi varsayılır; seçenek belgelenmemiş | Aynı | 12 ses adı (Alina, Cem, Cole, Giray, Leon, Lina, Linda, Mustafa, Sarp, Selin, Sema, Soras). **Cinsiyet README'de belirtilmiyor; isimden çıkarım yapılmadı** |
| Çevrimdışı | İndirildikten sonra evet (GPU gerekir) | Evet (Mac) | Evet, ilk indirmeden sonra (README) |
| Cihaz / RAM / gecikme | iPhone için uygun değil | iPhone için uygun değil | Ölçülmedi. 402 MB FP32 ağırlık eklenti belleği (uzantı sınırları) için risklidir; yalnızca ana uygulamada isteğe bağlı indirme düşünülebilir |
| Uzun metin | `max_len=4096` token; parçalama yok | Aynı | README: girdi otomatik parçalanır (300 karakter varsayılan), parçalar araya sessizlik koyarak birleştirilir (bizim `TextSegmenter`/`WAVStitcher` ile uyumlu fikir) |

## Ek doğrulama: NeuVoice ↔ Supertonic-3 (HF LFS sha256 karşılaştırması, 2026-12-18)

- `thelamapi/neuvoice` içindeki **dört ONNX ağırlık dosyası** (`duration_predictor`, `text_encoder`, `vector_estimator`, `vocoder`) `Supertone/supertonic-3` ile **bayt bayt aynıdır** (aynı LFS sha256). Yalnızca `tts.json` ve `unicode_indexer.json` farklıdır; ses stilleri Lamapi'ye özgü 12 JSON'dur. Yani "Supertonic-3 tabanlı" iddiası doğrulandı; ağırlıklarda ek eğitim/ince ayar yok (değişiklik yapılandırma ve ses stillerinde).
- Birincil kaynak `Supertone/supertonic-3`: model **OpenRAIL-M**, örnek kod **MIT**, Türkçe (`tr`) dahil 31 dil, 10 hazır ses stili `F1–F5` ve `M1–M5` (dosya adı kadın/erkek ayrımını ima eder; kulakla doğrulanmadı), README: "daha kararlı okuma, ifade etiketleri". Yani NeuVoice yerine doğrudan upstream ile prototip yapmak hem lisans hem ses-cinsiyeti etiketi açısından daha temiz görünüyor.
- Ağırlıklar FP32 gibi görünen ≈398 MB (ONNX toplamı; nicemleme sürümü bu oturumda incelenmedi).

## Ölçümler: Supertonic-3, Linux x86, çevrimdışı sandbox (2026-12-18)

**Kapsam ve sınır:** Bunlar **iPhone ölçümü değildir.** Ortam: 4 çekirdekli Intel Xeon (çekirdek başına 1 iş parçacığı), 16 GB RAM, onnxruntime 1.29.0 (CPU), numpy 2.5.3. Aynı ağırlıklar iPhone'da farklı hız/bellek verir (ARM, ORT iOS derlemesi, ısıl kısılma). Ses kalitesi **dinlenmedi**; üretilen WAV'lar yalnızca depo dışında (`~/.model-lab/out`) tutuldu, repoya eklenmedi.

**Yöntem:** Üçüncü taraf paket/örnek kod **çalıştırılmadı**; MIT örnek kodu yalnızca metin olarak okundu (varsayılan 8 adım, hız 1,05, 300 karakterlik parçalar). Kendi ince çalıştırıcımız: `docs/research/supertonic-runner.py` (yalnızca `onnxruntime` + `numpy`, <200 satır). Ağırlıklar yalnızca `curl` ile Hugging Face'ten (`Supertone/supertonic-3`, revizyon `3cadd1ee…`) indirildi. Çıkarım ağ kapalıyken yapıldı (`unshare -rn` ile ağ ad alanı boş; doğrulama: DNS çözümü `gaierror`):

```
unshare -rn python3 -I docs/research/supertonic-runner.py --params ...
unshare -rn python3 -I docs/research/supertonic-runner.py --model-dir <sup> --voice F1 --threads 1|4 --steps 8|4|2 --runs 3 --out <out>
```

(Tam argüman listesi için dosyanın başındaki `argparse` bölümüne bakın.)

**Parametre / boyut (ölçüldü):**

| Model | Dosya (FP32) | Parametre |
| --- | --- | --- |
| duration_predictor | 3,70 MB | 0,86 M |
| text_encoder | 36,4 MB | 9,00 M |
| vector_estimator | 256,5 MB | 64,01 M |
| vocoder | 101,4 MB | 25,34 M |
| **Toplam** | **398,1 MB** | **≈99,2 M** (README "99M" ile uyumlu) |

HF deposunda yalnızca FP32 ONNX var; resmî nicemlenmiş sürüm yok. Topluluk INT8/Core ML dönüşümleri var (örn. `q3146dq4/Supertonic-3-ONNX-INT8`, `FluidInference/supertonic-3-coreml`, `aufklarer/Supertonic-3-CoreML`) — **bu oturumda indirilmedi/incelenmedi; lisans ve kalite doğrulanmadı**.

**Hız ve bellek (ölçüldü; 3 çalıştırma, değerler birbirine ±%3 yakın; `tr100` = 88 karakter → 6,41 sn ses, `tr250` = 279 karakter → 20,13 sn ses; çıkış 44,1 kHz; ses F1/M1):**

| İş parçacığı | Adım | tr100 süre / RTF | tr250 süre / RTF | Tepe RSS |
| --- | --- | --- | --- | --- |
| 1 | 8 (varsayılan) | 1,93 sn / 0,30 | 6,8–6,9 sn / 0,34 | 607 MB |
| 1 | 4 | 1,20 sn / 0,19 | 3,93 sn / 0,195 | 608 MB |
| 1 | 2 | 0,75 sn / 0,12 | 2,4 sn / 0,12 | 607 MB |
| 4 | 8 | 1,11–1,13 sn / 0,175 | 3,12–3,15 sn / 0,156 | 607 MB |
| 4 | 4 | 0,66 sn / 0,10 | 1,76–1,81 sn / 0,088 | 612 MB |
| 4 | 2 | 0,41 sn / 0,065 | 1,06 sn / 0,053 | 609 MB |

(RTF = üretim süresi / ses süresi; küçük = hızlı. Tek bir `tr250 4 iş parçacığı 2 adım` çalıştırması 1,47 sn çıktı: gürültü, ortalamadan sapma.)

- **Yükleme:** 0,56–0,65 sn (dört model), yükleme sonrası RSS ≈ 468–473 MB; **tepe ≈ 607–612 MB** (300 karakterlik parçaya kadar; artan metin parçalara bölündüğünden tepe büyük ölçüde sabit kalır).
- **Süre dağılımı (1 iş parçacığı, 8 adım, tr250):** vector_estimator ≈ 6,0 sn (≈%87), vocoder ≈ 0,84 sn, geri kalanı ihmal edilebilir. Adım sayısı süreyi neredeyse doğrusal azaltır; **adım azaltmanın ses kalitesine etkisi değerlendirilmedi** (dinleme gerekir).
- Karşılaştırma için EMA'nın mevcut modelleri: `text.onnx` 4,8 MB + `sound.onnx` 18,1 MB + `decoder.onnx` 12,0 MB (+ `normalizer.wasm` 1,2 MB) ≈ **36 MB**. Supertonic-3 FP32 ağırlıkları yaklaşık **11 kat** daha büyük.

**Çıkarım (yalnız bu ölçümlerden, tahmindir):** İş parçacığı ölçeklemesi tek çekirdekte RTF ≈ 0,3 / dört çekirdekte ≈ 0,16 (8 adım). Bir iPhone çekirdeği x86 Xeon çekirdeğiyle aynı hızda varsayılamaz; yalnızca büyüklük mertebesi olarak, uzun bir kitabı çevrimdışı işlemek için hız sorun değil gibi görünüyor, **bellek (≈0,6 GB tepe + iOS ek yükü) ve 398 MB indirme asıl engel**. Ses uzantısı (system speech) için bu bellek riskli, bu yüzden yalnızca ana uygulamada, isteğe bağlı indirme olarak düşünülebilir.

**Pil: ölçülmedi.** Cihazda enerji ölçümü yapılmadı. Yalnızca mantıksal tahmin: EMA'ya göre ağırlık ≈11× büyük ve RTF'nin 8 adımda en az birkaç kat yüksek olması beklenir; uzun kitap üretimi EMA'dan belirgin biçimde fazla enerji tüketir. Sayı vermiyorum; cihazda Instruments > Energy Log gerekir.

**Çok dillilik ve cinsiyet:** README ve `tts.json`: 31 dil, Türkçe (`tr`) dahil (Türkçe sentezi çalıştı; telaffuz kalitesi **dinlenmedi**). Hazır sesler `F1–F5` ve `M1–M5` (dosya adlarına göre 5 kadın / 5 erkek; kulakla doğrulanmadı). Özel ses stilleri ayrı satın alınan ücretli bir araçla üretiliyor (Voice Builder) — **ücretli, EMA hedefine uygun değil.**

## Lisans notları (Supertonic-3 `LICENSE` metni okundu; hukuki görüş değildir)

Model: **BigScience Open RAIL-M** (yerel `LICENSE` dosyası, 2026-12-18). Uygulamaya gömülürse, metne göre:

- **Madde 4(a):** Ek A kullanım kısıtları, ses modelini/türevini içeren uygulamanın kullanım sözleşmesine **uygulanabilir hüküm olarak eklenmeli** ve sonraki kullanıcılara bildirilmeli.
- **4(b):** Lisans kopyası alıcılara verilmeli; **4(c):** değiştirilen dosyalar değişiklik bildirimi taşımalı; **4(d):** telif/atıf bildirimleri korunmalı.
- **5:** Kullanıcılar da bu kısıtlara uymayı kabul ettirilmeli.
- **Ek A (özet):** yasa dışı kullanım, küçükleri sömürme, kasıtlı yanlış bilgi, kimlik ifşası, **makine üretimi içeriğin makine üretimi olduğu belirtilmeden yayılması (e)**, taciz, **izinsiz taklit/deepfake (g)**, tıbbi tavsiye (l), adli/göç/kolluk amaçlı kullanım (m) vb. yasak. Özellikle **(e)**, EMA'nın sesli kitap dışa aktarımı için önem taşır: dışa aktarılan dosyaların "yapay ses" olduğunu belirtme yükümü uygulama arayüzüne/şartlara yansıtılmalı.
- **7:** Lisans sahibi kullanımı uzaktan kısıtlama/modeli güncelleme hakkını saklı tutuyor. Çevrimdışı ve donmuş dağıtım için bu madde hukukçuyla netleştirilmeli.
- **6:** Üretilen çıktı üzerinde lisans sahibi hak iddia etmiyor; sorumluluk kullanıcıda.
- Örnek kod MIT; model OpenRAIL-M. NeuVoice (Lamapi) ağırlıkları aynıdır, ek kısıt/şart getirip getirmediği ayrıca okunmalı.

Bu madde listesi benim okumamdır; **sahibin hukuki incelemesi olmadan uygulamaya gömülmemelidir.**

## Gözlenen iOS yolları (web araması, 2026-12-18; doğrulanmadı)

- Resmî depo (`github.com/supertone-inc/supertonic`) bir iOS örnek projesi ve ONNX Runtime ile Swift çalışma yolu içeriyor; topluluk Core ML dönüşümleri (FP16, iOS 17+/18+ hedefli) ve FluidAudio üzerinden Swift kullanımı bildirilmiş. Bunların hiçbiri bu oturumda çalıştırılmadı; üçüncü taraf kaynaklar güvenilmez kabul edilir.
- Kaynaklar: https://github.com/supertone-inc/supertonic · https://huggingface.co/Supertone/supertonic-3 · https://huggingface.co/FluidInference/supertonic-3-coreml · https://huggingface.co/aufklarer/Supertonic-3-CoreML · https://huggingface.co/q3146dq4/Supertonic-3-ONNX-INT8

## Cihazda bekleyen (BEKLEYEN)
1. iPhone'da ORT ile tepe bellek, ilk ses süresi, RTF, ısı (15 dk sürekli üretim), Instruments Energy Log.
2. Türkçe telaffuz ve F/M seslerinin **insan dinlemesi**; 8/4/2 adım kalite farkı.
3. Hukuki lisans incelemesi (özellikle 4(a), 7, Ek A (e)).
4. Sahibin onayı: ağır model eklemek sahibin açık onayını gerektirir (bu oturumda eklenmedi).

## Sonuç

- **Trendyol-TTS ve MLX portu:** GB'lar mertebesinde, GPU/Apple Silicon Python gerektiriyor; hafif, çevrimdışı, eski cihazlarda çalışan çekirdek hedefiyle uyumsuz. **Benimsenmedi.**
- **NeuVoice / Supertonic-3:** tek teknik olarak makul aday (ONNX, 10–12 ses; NeuVoice ağırlıkları upstream ile aynı). Ancak (1) OpenRAIL/Supertonic-3 lisans incelemesi, (2) Türkçe dinleme değerlendirmesi, (3) ardışık düzenin iOS'ta yeniden uygulanması, (4) cihazda RAM/gecikme/pil ölçümü yapılmadan ürüne **eklenmedi** (Linux ölçümü yukarıda). Eklenecekse: isteğe bağlı indirilen paket, yalnızca ana uygulamada, EMA varsayılan kalır, ses seçici gerçek ayrı stilleri gösterir.
- Sahte ses seçeneği, perde kaydırma ile "yeni anlatıcı" eklenmedi.

## Önerilen küçük prototip (sonraki oturum; adım 1–2'nin Linux kısmı yapıldı, yukarıya bakın)
1. Mac/Linux'ta `onnxruntime` + resmî `neuvoice` paketi, izole dizinde (üçüncü taraf kod güvenilmez kabul edilir), Türkçe 10 cümle × 12 ses → WAV; kulakla puanlama (insan).
2. Aynı makinede: tepe RSS, ilk ses süresi, gerçek-zaman çarpanı; ortamı raporla.
3. Lisans metinlerini (OpenRAIL-M Supertonic-3 + Lamapi değişikliği) hukuki olarak oku; `docs/DEPENDENCIES.md`'ye ekle.
4. Ancak 1–3 olumluysa iPhone (A15+) üzerinde ORT ile tek-parça deney.
