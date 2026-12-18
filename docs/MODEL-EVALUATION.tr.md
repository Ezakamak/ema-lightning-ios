# Ek ses / yeni model değerlendirmesi (2026-12-18)

Kaynak: Hugging Face model sayfaları, README ve dosya listeleri (resmî sayfalar, 2026-12-18'de okundu; dosya boyutları LFS meta verisinden).
**Hiçbir model bu oturumda çalıştırılmadı; kalite, hız, RAM ve pil için ölçüm yok.** Aşağıdaki "doğrulanmadı" ifadeleri bilerek bırakılmıştır.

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

## Sonuç

- **Trendyol-TTS ve MLX portu:** GB'lar mertebesinde, GPU/Apple Silicon Python gerektiriyor; hafif, çevrimdışı, eski cihazlarda çalışan çekirdek hedefiyle uyumsuz. **Benimsenmedi.**
- **NeuVoice / Supertonic-3:** tek teknik olarak makul aday (ONNX, 10–12 ses; NeuVoice ağırlıkları upstream ile aynı). Ancak (1) OpenRAIL/Supertonic-3 lisans incelemesi, (2) Türkçe dinleme değerlendirmesi, (3) ardışık düzenin iOS'ta yeniden uygulanması, (4) RAM/gecikme ölçümü yapılmadan ürüne **eklenmedi**. Eklenecekse: isteğe bağlı indirilen paket, yalnızca ana uygulamada, EMA varsayılan kalır, ses seçici gerçek ayrı stilleri gösterir.
- Sahte ses seçeneği, perde kaydırma ile "yeni anlatıcı" eklenmedi.

## Önerilen küçük prototip (sonraki oturum)
1. Mac/Linux'ta `onnxruntime` + resmî `neuvoice` paketi, izole dizinde (üçüncü taraf kod güvenilmez kabul edilir), Türkçe 10 cümle × 12 ses → WAV; kulakla puanlama (insan).
2. Aynı makinede: tepe RSS, ilk ses süresi, gerçek-zaman çarpanı; ortamı raporla.
3. Lisans metinlerini (OpenRAIL-M Supertonic-3 + Lamapi değişikliği) hukuki olarak oku; `docs/DEPENDENCIES.md`'ye ekle.
4. Ancak 1–3 olumluysa iPhone (A15+) üzerinde ORT ile tek-parça deney.
