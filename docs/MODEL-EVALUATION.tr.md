# Ek ses / yeni model değerlendirmesi (2026-12-18)

**2027-01-02:** Ahenk Cep, Seda, Okur, Neo Axion Nano ve Enpe Studio entegre edildi; kendi ölçümlerimiz `NEW-VOICES-2027-01.tr.md` içinde.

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

## Enpe AI TTS · Antalia-2 Mini · Yazgı-TTS-1 (sahibin istediği ikinci tur, 2026-12-18)

Supertonic-3 entegrasyonu sahibin isteğiyle **duraklatıldı** (ölçümler yukarıda; kod eklenmedi). Aşağıdaki üç Türkçe modelin kartları, `config`/dosya listeleri ve (Enpe için) tarayıcı demosunun kaynak kodu okundu. **Kalite, hız ve doğruluk sayıları modellerin kendi kartlarındaki beyanlardır; ben hiçbirini kulakla dinlemedim, WER/UTMOS yeniden ölçmedim.** Yalnızca Enpe için aşağıda ayrıca *kendi ölçümlerim* var.

| | **Enpeai/enpe-ai-tts** | **cloud0day3/antalia-mini** (Antalia-2 Mini 1.0.1) | **erkamk/yazgi-tts-1** |
| --- | --- | --- | --- |
| Lisans | **Apache-2.0** (vokoder Vocos MIT; normalizer-tr Apache-2.0; GPL yok) | **Apache-2.0** (eğitim sentetik: VoxCPM2 çıktısı, Apache-2.0) | **Apache-2.0**; eğitim verisi atıfları ağır (Alania CC BY 4.0, YODAS2 videoya göre CC BY 3.0, Common Voice CC0, MediaSpeech/FLEURS CC BY 4.0; `ATTRIBUTION.md` ≈237 KB) |
| Parametre / mimari | 26,3 M · akış eşleme (Conformer + AdaLN-DiT) + Vocos | 7,6 M · tek ses, 48 kHz | 81 M · otoregresif konuşmacı (56 M) + kod tahmincisi + 24 kHz kodek |
| Çalıştırılabilir biçim | **ONNX (depoda)**: Turbo6 INT8 **84 MB** (encoder 9,7 + decoder_step 23,8 + vocos 54,2), Studio FP32 153 MB | Ağırlıklar safetensors (30,5 MB fp32 / 15,3 MB fp16); **ONNX yalnızca HF Space'te** (`cond/flow/text/vocoder`, ≈31 MB fp32; fp16/int8 ≈15/10 MB) | **Yalnızca PyTorch** `model.pt` 225 MB + `codec.pt` 388 MB (≈613 MB); ONNX/Core ML yok |
| Ses sayısı | **9** (5 erkek, 4 kadın) | **1** (sentetik erkek) | 8 (4 kadın, 4 erkek) — SpeechBrain gömmeleri |
| Kart UTMOS22 / WER (Freya-TR-Eval, beyan) | Turbo6 **3,58** / %3,02 · Studio 3,72 / %2,89 | **3,18** / %1,09 | **4,01** / %0,90 (kartlarındaki tabloya göre en iyisi) |
| Kart hız (beyan) | Turbo6 RTF 0,082 (CPU, 4 iş parçacığı, native ORT) | RTF 0,052 (8 vCPU) | RTF 0,17 (M5, 4 iş parçacığı, PyTorch) |
| EMA'nın kartta verilen karşılığı | EMA Lightning UTMOS 3,30 / WER %1,04 | (EMA'dan düşük UTMOS, benzer WER) | — |
| iOS uyumluluğu | **Mevcut WKWebView + onnxruntime-web (WASM) altyapımızda çalışır** (aynı runtime, ek C/Swift ORT kodu gerekmez) | Çalışır görünür (ONNX + JS ön ucu) ama ayrı ön uç (sözlük, sembol tablosu, son işleme) taşınmalı | **Çalışmaz**: otoregresif model + kodek için dönüşüm projesi gerekir (ONNX/Core ML), kanıtlı yol yok |
| Depolama | 84 MB | 10–31 MB | ≈613 MB |
| Bellek (benim ölçümüm) | Aşağıda | ölçülmedi | ölçülmedi (PyTorch; yüzlerce MB, kesin değil) |
| Uygunluk | **Entegre edildi (isteğe bağlı paket)** | **Entegre edilmedi** (gerekçe aşağıda) | **Entegre edilmedi** (gerekçe aşağıda) |

**Enpe AI Turbo6 — kendi ölçümlerim (Linux x86, aynı onnxruntime-web 1.30 WASM çalışma zamanı, tek iş parçacığı; cihaz DEĞİL):**
- Aynı üç cümlelik metin (≈7,5 sn ses): Node'da yalnızca model yükleme 0,5 sn, üretim 3,4 sn (RTF ≈0,45). Headless Chromium'da **gerçek köprü+worker zinciri**: ilk istek (yükleme dahil) 4,1 sn, aynı oturumda ikinci parça (2,4 sn ses) 1,3 sn.
- Tepe bellek (en yoğun Chromium işlemi, RSS): **Enpe ≈ 519 MB**, aynı yöntemle **EMA ≈ 314 MB** (≈1,65×). Yani EMA'dan bellekte ağır; iPhone 7 Plus gibi 3 GB RAM'li cihazlarda WebContent sınırına yaklaşabilir — **cihazda ölçülmedi, sizin test listenizde.**
- ORT grafik optimizasyon düzeyi karşılaştırması (Node): `all` en hızlı (RTF 0,45) ve en az bellekli sonuca yakın; `basic`/`disabled` hem yavaş hem daha fazla RSS verdi → `all` bırakıldı.
- Çıktı yalnızca sayısal olarak doğrulandı (sonlu, RMS ≈0,12, tepe ≈0,75, süre beklenen aralıkta). **Telaffuz/doğallık dinlenmedi**; "Enpe EMA'dan doğal" iddiası doğrulanmış değildir (kartı yalnızca UTMOS 3,58 vs 3,30 diyor, WER daha kötü: %3,02 vs %1,04).
- Model dosyaları sabitlenmiş HF revizyonundan (`45d601af…`) indirildi, sha256 LFS meta verisiyle eşleşti; uygulama aynı değerleri pinli tutar ve indirmeyi bunlarla doğrular.

**GÜNCELLEME 2026-12-19 — Antalia-2 Mini artık isteğe bağlı indirilebilir paket olarak entegre** (aşağıdaki gerekçe ilk turun kararıdır; sahibin yeni talebiyle değişti). Paket 31,3 MB, SHA-256 doğrulamalı, R2'de barındırılıyor; dinleme kalitesi ve cihaz RAM/pil ölçümü YAPILMADI. **Yazgı düzeltmesi:** "613 MB, PyTorch-only" iddiası yanlıştı (388 MB'lık encoder yalnızca ses klonlama içindir); 4 ONNX grafiği INT8 ≈97 MB, PyTorch ile 24/24 kare uyumlu, yerel ORT RTF 0,22–0,35, tepe RSS ≈330 MB; **GÜNCELLEME 2026-12-19 (akşam): Yazgı da isteğe bağlı indirme olarak entegre edildi** — yalnızca yerel ONNX Runtime yolu; ön uç Python ile 466/466 aynı, açgözlü üretim kare kare aynı (Linux). Cihazda hız/RAM/dinleme ölçülmedi.

**Neden Antalia-2 Mini entegre edilmedi:** tek (sentetik) erkek ses; kartın kendi tablosunda EMA'dan düşük UTMOS; Enpe zaten 5 erkek + 4 kadın ses veriyor. ONNX'ler model deposunda değil bir Space'te, ayrı JS ön ucuyla (sözlük + sembol tablosu + EQ/de-esser son işlemi); ikinci bir paket/ön uç yazmak küçük kazanç için bakım yükü. Hafif ve lisansı temiz olduğundan, sahibi isterse aynı `VoicePack` mekanizmasıyla sonradan eklenebilir.

**Neden Yazgı-TTS-1 entegre edilmedi:** kart verilerine göre en doğal aday (UTMOS 4,01, WER %0,90), ama yalnızca PyTorch ağırlıkları var (≈613 MB), otoregresif üretici + kodek iOS'ta çalışan bir biçime dönüştürülmedi ve dönüşüm tek oturumda doğrulanamaz. 613 MB indirme + yüksek RAM, "hafif" hedefiyle de gerilimli. **Gelecek aday:** biri resmi ONNX/Core ML dışa aktarımı yayımlarsa yeniden değerlendirilmeli; sahibin kendi modeli ise (erkamk) dışa aktarım onun tarafından yapılabilir.

**Sonuç:** Enpe AI Turbo6, isteğe bağlı indirilebilir paket olarak eklendi (9 ses; Ayarlar ▸ Alternatif sesler; EMA varsayılan ve gömülü kalır). Gömülü EMA dosyalarına, konuşma sağlayıcı uzantısına (sistem sesi) ve ardışık düzenine dokunulmadı.

## Enpe AI hızlandırma: akışlı çalma + native Core ML (2026-12-19)

**Sorun (sahip ölçümü, iPhone 15 Pro, 1.4.0):** 2.713 karakterlik metinde Enpe, ilk sesi vermeden ≈2 dakika bekletiyor (WKWebView + onnxruntime-web/WASM, tüm metin bitmeden çalma yok).

**Yapılanlar**
1. **Akışlı çalma** (`StreamingPlayback`): uzun metnin ilk parçası en fazla 160 karakterlik tam cümlelerden oluşur; her parça diske yazılır yazılmaz AVAudioEngine kuyruğuna girer. Bütün metin bitince birleşik kayıt yalnızca kaydedilir, tekrar çalınmaz.
2. **Native Core ML yolu** (`EnpeCoreMLEngine`, yalnızca iOS 18+): WebView/WASM yerine Core ML; metin kuralları aynı JS kodunun JavaScriptCore'da çalıştırılmasıyla korunur, DSP (Euler adımı, ISTFT, 24→48 kHz) saf Swift (`SpeechCore/Enpe/EnpeDSP.swift`, JS'e karşı altın testli). Ayarlar ▸ Alternatif sesler ▸ Hızlandırma: Otomatik / Yalnız CPU / CPU+GPU / CPU+Neural Engine / ONNX (eski yol). EMA varsayılan ve gömülü motor olarak kalır.
3. **Desteklenmeyen operatörler:** INT8 ONNX'te `DynamicQuantizeLinear` + `MatMulInteger` var; Core ML'de karşılığı yok ve Neural Engine çalıştırmaz. Çözüm: ağırlıklar float32'ye çevrilir (`scripts/coreml/enpe_dequant.py`; mel farkı INT8'e göre ≈%1,4–2). Geri kalan operatörlerin hepsi standart MIL operatörlerine çevrildi (linear, conv, layer_norm, softmax, matmul, silu, gelu, sin/cos); `Clip(min='')` x−relu(x−c) olarak yeniden yazıldı. Çıkarım sonrası desteklenmeyen operatör kalmadı.
4. **Ses kalitesini koruma:** sabit şekilli (bucket: token 64/128/192, kare 256/512/1024/1536) modellerde dolgu **maskesiz kaliteyi bozar** (ölçüldü: mel hatası %6–7, kodlayıcı %14–24); bu yüzden her Conv'a `pad_mask`, her Softmax'a `pad_bias` eklenir. Maskeli+dolgulu çıktı tam uzunluklu grafikle ≈1e-6 farkla aynı (CI'da her bucket için doğrulanıyor). float16 ML Program, iOS 18 çok fonksiyonlu paket (ağırlıklar bir kez): encoder 12,5 + decoder 43,8 + vocos 27,3 ≈ 84 MB.

**Cihaz ölçümü (sahip, iPhone 15 Pro, ses erkek_3, 392 karakter, 29,4 sn ses, 2. çalışma = sıcak)** — uygulamanın "Hız ölçümü yap" aracı:

| Seçenek | 1. çalışma (yükleme dahil) | 2. çalışma | Gerçek zamanlıya göre |
|---|---|---|---|
| Otomatik | 11,0 sn | 0,7 sn | 40,6× |
| CPU + Neural Engine | 10,8 sn | 0,8 sn | 38,9× |
| Yalnız CPU | 2,2 sn | 1,0 sn | 28,9× |
| CPU + GPU | 13,0 sn | 1,4 sn | 21,6× |

Çözücü 0,33 sn (otomatik/NE) – 0,53 (CPU) – 0,76 (GPU) / 30 çağrı; DSP 0,46 sn artık en büyük kalem. Otomatik ≈ Neural Engine süreleri; Neural Engine'in gerçekten kullanıldığı cihazda `MLComputePlan` ile **doğrulanmadı** (çıkarım). GPU en yavaş. 2.713 karakter için ≈5 sn sentez **çıkarımdır, ölçülmemiştir**. Sahip: yeni yolda ilk ses hemen başladı, ses "gayet iyi" (öznel, yapılandırılmış dinleme değil).

**CI sınırı:** macos-26 runner'ı sanal makine; GPU/ANE yok ve Core ML modeli yüklerken/çalıştırırken segfault veriyor (cihazda sorun yok). CI'da Core ML sayısal paritesi ve süre ölçülemiyor; bu yüzden cihaz ölçümü esastır. Compute plan, runner'da yalnızca CPU gösterir ve bir şey kanıtlamaz.

**Hâlâ BEKLEYEN (cihaz/insan)**
- Uygulama kapatılıp açıldıktan sonra ilk çalışma süresi (11 sn derleme her açılışta tekrarlanıyor mu?); tekrarlıyorsa varsayılan Yalnız CPU yapılmalı.
- Core ML ↔ ONNX **kulakla** karşılaştırma (INT8→fp32→fp16 farkı), 15 dk sürekli üretimde ısı/pil/bellek, Neural Engine kullanımı (Instruments / MLComputePlan).
- Dağıtım: Core ML paketleri (≈84 MB) herkese açık bir yerde barındırılmıyor; önizleme build'i (`ios-testflight.yml` `bundle_coreml=true`) pakete gömer. Mağaza build'inde kapalı kalır. Barındırma (HF/R2/release) sahibin onayını gerektirir.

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

## Enpe AI paketi — cihazda bekleyen ek maddeler (BEKLEYEN)
5. Enpe seslerinin Türkçe doğallığı/telaffuzu ve 9 sesin kadın/erkek etiketlerinin **insan dinlemesi** (etiketler model kartındaki adlardır).
6. iPhone'da (özellikle 3 GB RAM'li eski cihazlarda) Enpe için WebContent tepe belleği, ilk ses süresi, RTF, ısı, pil; 1 saatlik sesli kitapta kararlılık.
7. Hugging Face'ten indirme: gerçek ağda ilerleme/iptal/hata davranışı; Gizlilik politikası sayfasının (speak.ekatech.net/privacy) isteğe bağlı indirme için güncellenmesi (sahibin işi).
