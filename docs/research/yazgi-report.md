# Yazgı-TTS-1 (erkamk/yazgi-tts-1) — mobil uygunluk, dönüştürme ve deneme raporu

Tarih: 2026-12-19 · Sahip talebi: "Yazgı-TTS-1'i entegre et; mobil uyumluluk, model dönüştürme, quantization, Core ML, lisans, RAM ve depolama gereksinimlerini araştır; doğrudan entegrasyon mümkün değilse alternatif yolları dene."
Bu belge `docs/MODEL-EVALUATION.tr.md` içindeki "yalnız PyTorch, dönüştürülmedi, çalışmaz" sonucunu **deneyle günceller**. Uygulama koduna dokunulmadı; yalnızca `scripts/research/yazgi/**` ve bu belge eklendi.

**Ölçüm ortamı:** Linux x86-64 container, 4 vCPU, Python 3.13, torch 2.16 / onnxruntime 1.32 / coremltools 9.0 (torch 2.7 ile). **Hiçbir sayı iPhone/iPad'de ölçülmedi.** Ses **dinlenmedi**; "doğal" iddiası yoktur. Kartın UTMOS/WER değerleri kartın beyanıdır, ben yeniden ölçmedim.

## 1. Sonuç (kısa)

| Soru | Cevap | Kanıt |
| --- | --- | --- |
| PyTorch → ONNX mümkün mü? | **Evet**, 4 küçük grafiğe bölünerek (önek gömme, KV önbellekli konuşmacı, kod tahmincisi+örnekleme, kodek çözücü). PyTorch ile **birebir**: açgözlü üretimde 24/24 kare aynı, kodek çözücü dalga biçimi farkı ≤1,2e-4 | §3 |
| Gecikme/hız | Linux x86'da yerel ORT, INT8, **RTF ≈ 0,22–0,35** (1–4 iş parçacığı); Node'da onnxruntime-web WASM tek iş parçacığı **RTF ≈ 0,56–0,62** | §5 |
| Boyut | Kartın 613 MB'ı yanıltıcı: 388 MB `codec.pt`'nin 72 M'lik kodlayıcısı yalnız ses klonlama içindir. Dağıtım paketi: **INT8 97,2 MB** (tam INT8) veya **160,4 MB** (INT8 LM + fp32 kodek); fp32 320 MB | §4 |
| Core ML | mlprogram dönüşümü **hatasız tamamlandı** (4 parça, desteklenmeyen op yok); FP16 toplam **161 MB**, INT8 ağırlıklı **≈82 MB**. **Linux'ta çalıştırılamadı** → doğruluk/hız bilinmiyor | §6 |
| WKWebView + onnxruntime-web | Çalışıyor ama bellek: Node tepe RSS **585–659 MB** (INT8) — Enpe (≈519 MB Chromium) ve EMA (≈314 MB) ile aynı koşullarda değil ama daha ağır; **önerilmez** | §7 |
| Lisans | Model+kod **Apache-2.0**, OpenRAIL değil. Eğitim verisi atıfları (CC BY 3.0/4.0) zorunlu kredi gerektirir | §8 |
| Karar | **Kısmen (a)**: ONNX INT8 + **yerel ORT** (pakette zaten ORT 1.30 xcframework var) yolu teknik olarak uygulanabilir ve burada doğrulandı. **Entegre edilmedi**: Swift/JS metin ön ucu portu, cihazda RTF/RAM/dinleme ve barındırma eksik (§9) | — |

## 2. Kaynak model (HF'den indirilip okundu)

- Depo: `erkamk/yazgi-tts-1`, revizyon `87c89ad84556fb3f1c171f7f88a37ddc0f806b04`, son değişiklik 2026-10-31. `config.json`: `model_type: yazgi-tts`, 24 kHz, 12,5 kare/sn.
- Dosyalar (LFS SHA-256 = indirdiğim dosyayla eşleşti, `sha256sum` ile doğrulandı): `model.pt` 225.063.723 B (`ba8acbd3…`), `codec.pt` 387.579.887 B (`34bb58a6…`), 8 ses `voices/*.npz` (3–4 KB; `codes` int16 [T,16] + `spk` fp32 [256]), kaynak `yazgi_tts/*.py`, LICENSE, NOTICE, ATTRIBUTION.md (237 KB). ONNX/Core ML yok.
- Mimari (kod okundu): **otoregresif konuşmacı** (12 katman, dim 512, 8 kafa, RoPE, SwiGLU; metin = karakter, vocab 49) her 80 ms'lik kare için **1. kodu** tahmin eder; küçük **kod tahmincisi** (4 katman, dim 256) kalan 15 kodu sırayla üretir. Kodek: 16 × 2048 FSQ kodu, 12,5 Hz; **çözücü** = 4 katmanlık pencereli transformer + ConvNeXt + ISTFT (örnekleme hızında evrişim yok).
- Parametreler (ölçtüm, `01_inspect.py`): TTS **56,25 M** (konuşmacı 40,9 · tahminci 3,4 · 15 baş 7,9 · ses kodlayıcı 1,95 · diğer); kodek kodlayıcı **71,7 M** (yalnız klonlama), nicemleyici 0,1 M, **çözücü 25,1 M**. Kart "81 M" der = 56 + 25.
- Ses başına sabit girdi: referans kod + konuşmacı gömmesi → **önceden hesaplanabilir 4×512 jeton** (8 ses = 64 KB). Ses klonlama (kodlayıcı + SpeechBrain) pakete **girmez**; kart da zayıf olduğunu söylüyor.
- Metin ön ucu: `normalizer-tr==0.7.0` (Rust, Apache-2.0) + `frontend.py`/`turkish_text.py` içindeki ~8 KB düzenli ifade/kural (kısaltma harfleme, tarih, saat, birim…).

## 3. ONNX dışa aktarımı (PyTorch ile eşdeğerlik)

`scripts/research/yazgi/modules.py` ağırlıkları paylaşarak dışa aktarılabilir yeniden yazımlar içerir (SDPA→elle dikkat, karmaşık `polar/irfft/fold` → kosinüs/sinüs taban matrisi + kaydırmalı toplama, `torch.multinomial` → **Gumbel-max** ile aynı dağılım; gürültü girdi olarak verilir). Opset 17, `dynamo=False`.

| Grafik | Girdi → çıktı | fp32 boyut |
| --- | --- | --- |
| `prefix_embed` | ses jetonları [1,4,512], metin kimlikleri → x | 0,1 MB |
| `talker` | x, geçmiş K/V [12,1,8,P,64] (P=0 → önek) → h, yeni K/V | 163,8 MB |
| `tail` | h, Gumbel gürültüsü, 1/T → kare [1,16], eos, sonraki x (tahminci 16 adım **grafik içinde**) | 52,0 MB |
| `codec_decoder` | kodlar [1,16,T] → ses [1,T·1920] (dinamik T) | 104,3 MB |

Kare başına **2 ORT çağrısı** (talker, tail). Aynı kare dizisi PyTorch'taki `TTS.generate` ile karşılaştırıldı (`04_parity_onnx.py`, çalıştırıldı):

```
codec T=7:   max|Δ|=5.38e-06   codec T=50: 1.14e-04   codec T=163: 1.24e-04   (ref rms 0.10–0.12; uzunluk aynı)
açgözlü: PyTorch 24 kare, ORT 24 kare; ilk 24 karede birebir eşit kare oranı = 1.000
Tail (rastgele h, aynı gürültü, 20 kare × 16 kod): farklı kod sayısı = 0
```
Ayrıca onnxruntime-web (WASM) fp32 paketi, Python-ORT ile **aynı kareleri** üretti (24/24 ve 89/89 kare, `11_ortweb_node.mjs`).

Kodek kodlayıcı pakete girmez; yalnız 1 kez sessizlik karesi için kullanıldı (`silence_frame`, 16 sayı, manifest'te).

## 4. Nicemleme ve boyutlar

`06_quantize.py`: onnxruntime `quantize_dynamic`, yalnız MatMul ağırlıkları INT8 (QInt8). **Ders:** eski ihraççı 2B `Linear`'ı `Gemm`'e çevirir (nicemlenmez) ve yeniden kullanılan ağırlıklar için `Identity` kopyaları bırakır (tail 28,6 MB'ta kalıyordu); 3B girdiyle `MatMul` yazmak + `quant_pre_process` ile tail **14,7 MB**'a indi.

| Paket | talker | tail | kodek | toplam (ses+gömme dahil) | Not |
| --- | --- | --- | --- | --- | --- |
| fp32 | 163,8 | 52,0 | 104,3 | **320 MB** | referans |
| **INT8 (hepsi)** `pkg_int8` | 41,2 | 14,7 | 41,1 | **97,17 MB** | önerilen taslak |
| INT8 LM + fp32 kodek `pkg_int8_lm` | 41,2 | 14,7 | 104,3 | **160,38 MB** | kodek duyarlılığına karşı güvenli seçenek |
| INT8 kanal-başı LM | 41,5 | 15,0 | 104,3 | 160,9 MB | |
| FP16 (onnxconverter-common) | 82,1 | 26,6 | 52,3 | ≈161 MB | **ORT'de yüklenmedi** (`Cast` tür uyuşmazlığı); ORT WASM/CPU için zaten kullanışsız. Yalnız boyut referansı |

### Kalite etkisi — yalnızca ölçülebilenler (dinleme YOK)

1. **Öğretmen zorlamalı kare uyumu** (aynı girdiyle fp32 vs INT8, 4 cümle, `07_quality.py`): 1. kod uyumu **%85** (kanal-başı INT8: %88), 16 kodun tamamı **%30** (%39). Kalan düzey kodları açgözlü seçimde gürültülüdür; INT8 aynı kodları üretmez.
2. **Kodek INT8 hatası** (aynı kodlar → dalga biçimi): SNR **18,0 dB**, log-mel L1 **0,090**. `int8_lm` paketinde kodek fp32 → SNR 149 dB (özdeş).
3. **Whisper ile yaklaşık WER** (8 cümle × 2 tohum = 16 ifade; referans = ön uç çıktısı olan yazıya dökülmüş metin; Whisper rakamla yazdığı için mutlak WER şişkin; **yalnız göreli**):

| Sistem | whisper-tiny WER / CER | whisper-small WER / CER |
| --- | --- | --- |
| PyTorch fp32 | 0,252 / 0,085 | 0,255 / 0,138 |
| ONNX fp32 | 0,270 / 0,094 | 0,248 / 0,136 |
| ONNX INT8 (hepsi) | 0,270 / 0,092 | 0,255 / 0,138 |
| ONNX INT8 LM + fp32 kodek | 0,270 / 0,090 | — |
| ONNX INT8 kanal-başı LM | 0,266 / 0,079 | — |
| WASM INT8 (8 ifade) | 0,273 / 0,107 | — |

Fark gürültü içinde (n=16). Bu, "INT8 anlaşılırlığı belirgin bozmuyor" demektir; **doğallık/UTMOS/telaffuz hakkında bir şey söylemez**. Kartın UTMOS 4,01 / WER %0,90 beyanı kartındır, doğrulanmamıştır.

## 5. Hız ve bellek (Linux x86, yerel ORT 1.32; cihaz DEĞİL)

PyTorch referansı (4 iş parçacığı, aynı makine): RTF 0,40–0,48; yükleme sonrası 957 MB RSS, tepe **1325 MB**.
Aşağıdaki ORT sayıları arka plan yükü olmadan ölçüldü (`05_bench_ort.py`; örnekli üretim, tohum 0, 13–15 sn ses):

| Paket | iş parçacığı | yükleme | RTF | tepe RSS (Python süreci) |
| --- | --- | --- | --- | --- |
| fp32 | 4 | 1,3 sn | 0,50–0,54 | 568 MB |
| INT8 | 4 | 0,7 sn | 0,32–0,35 | 330 MB |
| INT8 | 1 | 0,8 sn | **0,22–0,27** | 328 MB |
| INT8 LM + fp32 kodek | 4 | 0,8 sn | 0,36–0,39 | 412 MB |

(Süreç tabanı ≈60 MB; modeller yükleme sonrası INT8'de +≈150 MB, fp32'de +≈400 MB — `08_memory.py`.) Not: önceki ölçüm turlarında arka plan işi varken RTF 0,5–1,1 çıktı; ölçüm gürültülüdür, tek sayıya güvenmeyin. Kare başına süre: talker ≈ tail (her biri ≈12–15 ms INT8); tail grafiği ~1500 küçük düğümden oluşan açılmış bir döngü — **iyileştirme alanı var** (ör. ayrı tahminci grafiği veya özel kernel), denenmedi.
Akış desteği doğal: ilk ses için ≥10 kare (0,8 sn ses) gerekir; üretim zaten kare kare.

## 6. Core ML dönüşümü (coremltools 9.0, mlprogram, FP16, iOS 17 hedefi)

`09_coreml.py` / `10_coreml_pack.py`. coremltools 9.0 torch 2.7'ye kadar test edilmiş; **torch ≥2.9'da `torch.jit.trace` yok** → dönüşüm ayrı venv'de torch 2.7.0 ile yapıldı (`requirements-coreml.txt`).

| Parça | Sonuç | FP16 boyut | INT8 ağırlık | Not |
| --- | --- | --- | --- | --- |
| codec_decoder (sabit 50 kare ve esnek 4–250) | dönüştü | 52,3 MB | 26,4 MB | 1151/1217 MIL op |
| tail | dönüştü (ilk denemede `stack` türü hatası → `clamp` yerine `where` ile düzeltildi) | 26,7 MB | 14,0 MB | 6147 op; FP16'da Gumbel+argmax duyarlılığı bilinmiyor |
| talker_step (K/V esnek 1–1024) | dönüştü | 82,1 MB | 41,3 MB | 6 bit paletleme 31,0 MB |
| talker_prefill (t esnek 8–400) | dönüştü | 82,0 MB | — | `MultiFunctionDescriptor` ile `step`+`prefill` tek pakette **82,2 MB** (ağırlık tekilleşti; iOS 18+) |
| prefix_embed | dönüştü | 0,1 MB | — | |

Toplam: FP16 **≈161,3 MB**, INT8 ağırlıklı **≈82 MB**. **Desteklenmeyen op bildirilmedi** (Enpe'deki `MatMulInteger` sorunu burada yok: nicemleme Core ML'in kendi `linear_quantize_weights` aracıyla).
**Bilinmeyenler (Linux'ta kanıtlanamaz):** doğruluk (ONNX ile eşlik cihazda/macOS'ta doğrulanmalı), hız, Neural Engine kullanımı — esnek K/V şekli ANE'de çalışmaz, bunun için sabit boyutlu K/V ara belleği + maske yeniden yazımı gerekir (denenmedi); RAM; `compute_units` davranışı.

## 7. onnxruntime-web (WKWebView) olabilirliği

Uygulamanın paketlediği `ort-wasm-simd-threaded` (ORT 1.30) çalışma zamanıyla Node'da, tek iş parçacığı (`11_ortweb_node.mjs`; iOS WKWebView'de de uygulamanın kullandığı ayar): INT8 paketi **çalışıyor** (`MatMulInteger` WASM'da destekli).

| | yükleme | RTF | yükleme sonrası RSS | tepe RSS |
| --- | --- | --- | --- | --- |
| INT8 | 1,3–1,8 sn | 0,56–0,62 | 424–443 MB | **585–659 MB** |
| fp32 | 2,5 sn | 0,84–0,92 | 964–969 MB | 760–1243 MB |

Node tabanı ≈35 MB. Karşılaştırma için: belgedeki Enpe INT8 (84 MB) Chromium'da ≈519 MB, EMA ≈314 MB (farklı ölçüm düzeneği, birebir kıyas değil). Yazgı INT8 WASM'da Enpe'den **daha fazla** bellek istiyor. WKWebView WebContent bellek tavanı cihaza göre değişir ve burada **ölçülmedi**; fp32 (≥760 MB) kesinlikle, INT8 (≈600 MB) 3–4 GB RAM'li cihazlarda büyük olasılıkla risklidir. Not: sahibin iPhone 15 Pro'daki Enpe gözlemi (WASM yolu yavaş) Linux ölçümümüzden kabaca ≥1,4× yavaş bir cihaz/WASM çarpanı ima eder (belgedeki 2.713 karakter/≈2 dk'dan kaba tahmin) → Yazgı WASM'da gerçek zamana yakın veya altında kalabilir; **kesin değil**. Sonuç: **WASM yolu önerilmez**; INT8 paket yerel ORT ile çok daha ucuz (§5).
Ek bulgu: x86 yerel ORT ile WASM'ın INT8 sayısal yolları farklı → açgözlü kare dizileri birbirinden (ve fp32'den) erken ayrılıyor (WASM INT8, fp32 açgözlü diziyle 1. kod uyumu 8/24 ve 3/89). Bu tek başına kalite kaybı kanıtı değildir (örnekleme zaten T=0,8) ama **INT8 kalitesi cihazda ayrıca dinlenmeli**.

## 8. Lisans ve dağıtım gereksinimleri (hukuki tavsiye değildir)

| Bileşen | Lisans | Uygulama içi indirme + dağıtım için pratik sonuç |
| --- | --- | --- |
| Yazgı-TTS-1 kod + ağırlık | **Apache-2.0** (tam metin LICENSE'ta; kısıtlayıcı kullanım maddesi/OpenRAIL **yok**) | Değiştirilmiş (dönüştürülmüş, nicemlenmiş) ağırlıkları dağıtırken LICENSE + NOTICE'ı koru, **değişikliği belirt** (§4b). Telif: "Copyright 2026 Erkam Kavak" (NOTICE) |
| Eğitim verisi kredileri (NOTICE/README/ATTRIBUTION.md) | Alania sentetik konuşma CC BY 4.0; YODAS2 videoları CC BY 3.0 (her video yükleyicisine kredi); MediaSpeech, FLEURS CC BY 4.0; Common Voice CC0; metin FineWeb-2 ODC-By 1.0; Alania sesi VoxCPM2 ile üretilmiş | Model kendisi Apache-2.0 olarak yayımlanmış; yine de **uygulama içi krediler ekranı** (ATTRIBUTION.md ≈237 KB paketlenmeli veya bağlanmalı) önerilir. Üst akış koşullarının ağırlıklara yansımasının hukuki değerlendirmesi **sahibin sorumluluğunda** |
| normalizer-tr 0.7.0 | Apache-2.0 (Rust; üçüncü taraf bildirimleri tekerlekte) | Uygulama zaten d0bc1bc sürümünü (Apache-2.0) taşıyor, bildirimler mevcut |
| SpeechBrain spkrec-resnet-voxceleb | Apache-2.0 | **Gerekmez** (yalnız klonlama; hazır ses gömmeleri kullanılır) |
| ONNX Runtime | MIT | Zaten dağıtılıyor |
| Dönüşüm araçları (torch, onnx, coremltools) | BSD/Apache/MIT | Yalnız derleme zamanı; pakete girmez |

Barındırma: paketi sahibin HF deposundan (sabit revizyon + SHA-256) indirme, mevcut VoicePack yaklaşımıyla uyumlu; ağırlığı sahibi yayımlayıp kendi depo kopyasını vermediği sürece **üçüncü bir kişinin dönüştürülmüş kopyasını** önermiyorum.

## 9. Entegrasyon için kalan işler (bu oturumda yapılmadı) ve sahibe yönerge

1. **Metin ön ucu portu (en büyük iş):** `frontend.py` + `turkish_text.py` + normalizer-tr "preserve" ilkesi. Uygulamanın normalizer.wasm/FFI sürümü ilke seçeneği sunmuyor; Yazgı'nın ön ucu `ambiguity_policy="preserve"` ile çalışıyor. `13_normalizer_parity.*` ile Python 0.7.0 (preserve) vs uygulamanın wasm'ı **449 satırlık korpusta 308/449 aynı** (ör. `ANKARA`: korumada aynen kalır, varsayılanda harflenir; `04.12.2008`, `14:30` farklı). Çözüm: Rust FFI'ya ilke parametresi eklenip yeniden derleme + Swift/JS'te kuralların birebir portu + altın testler.
2. **Yerel ORT sürücüsü:** 4 grafik, K/V giriş/çıkış, Gumbel gürültüsü, sessizlik karelerini birleştirme, kodek pencereli akış (`synth.stream`: sol 16/sağ 4 kare bağlam). Pakette ORT 1.30.0 iOS xcframework zaten var; tam ORT çekirdeğinde `MatMulInteger` iOS ARM'da doğrulanmalı.
3. **Cihazda:** RTF, tepe RAM, ısınma, **dinleme testi** (INT8 vs fp32 kodek), 3 GB cihazlar.
4. Core ML (isteğe bağlı): macOS'ta ONNX/PyTorch ile sayısal eşlik, sabit şekilli K/V ile ANE.
5. Paketi barındırma + SHA-256 sabitleme; krediler ekranı; VoicePack `kind` (`.yazgi`) + yeni işçi/sürücü (mevcut `.enpe`/`.antalia` yolları kullanılamaz).

**VoicePack girdi taslağı** (değerler `pkg_int8`, `build_all.sh` tekrar üretimiyle; bayt/SHA-256 yerel, **henüz barındırılmadı → URL/SHA-256 sahibin yayımından sonra yeniden hesaplanmalı**):
```
id: "yazgi-tts-1-int8"      title: "Yazgı-TTS-1 sesleri (deneysel)"      kind: .yazgi (yeni)
engineName: "Yazgı"          licenseSummary: "Apache-2.0 · eğitim verisi atıfları (CC BY)"
voices: male-01..04 (erkek), female-01..04 (kadın)         totalBytes ≈ 97.171.674
files (bayt / sha256, yerel derleme):
  talker.onnx        41.206.496  8874ee84bcd9b3ba4576bcb57a22312e93e469c0815b78ba875e2fd34286c9fc
  tail.onnx          14.739.028  b93e0291cd84be4023b6211e2fa3d3b29afb45925ae7fdff79a8256392382b4c
  codec_decoder.onnx 41.057.173  1a3a15653ab67e2507c6366550876eb3e91201a23bffd97f82a2b3b6a1ba207c
  prefix_embed.onnx     103.441  37d15e9c7e04cf6e2ea26aee932bb381d4cb07c97eff31287673a9f6072710f4
  voices.f32             65.536  1570ca9d0aa4ee31e0fedc881ac50be2603359c89d58faff55413940a1a95a0b
  manifest.json          (sessizlik karesi, örnekleme ayarları; SHA-256 yayımda hesaplanır)
```
Alternatif: kodek fp32 (`codec_decoder.onnx` 104.262.195 B, `a07a1a4f…`) → toplam ≈160,4 MB.
Depolama: 97–160 MB (indirme). Tahmini RAM: yerel ORT INT8 modeller ≈ +150 MB, süreç tepesi ≈330 MB (Linux ölçümü; iOS'ta bilinmiyor). Tüm kullanıcıya dönük metin Türkçe olmalı; rıza ekranında boyut, lisans (Apache-2.0 + atıflar) ve silme yer almalı (mevcut mekanizma).

**Sahibin yeniden dışa aktarımı için:** `scripts/research/yazgi/build_all.sh` bu deponun hattıdır; en kısa yol, `modules.py`'yi `yazgi_tts` içine alıp (1) `model.pt`'den ses jetonlarını önceden hesaplayan, (2) K/V + örnekleme dışarıdan gürültüyle çalışan grafikleri yayımlamak; (3) 72 M'lik kodlayıcıyı ayrı dosya yapmak (`codec_decoder.pt` ≈100 MB fp32). Küçültme için en iyi kaldıraç: tahminci/baş ağırlıkları zaten küçük; talker 41 M ve kodek çözücü 25 M asıl yük — daha küçük/distile bir talker ve kodek kalite/boyut dengesini belirler.

## 10. Yeniden üretim

```
YAZGI_WORK=/büyük/disk/yazgi scripts/research/yazgi/build_all.sh      # HF indirme + SHA doğrulama → ONNX → parite → INT8 → paket → Core ML
```
Tam hat temiz bir çalışma dizininde yeniden çalıştırıldı: `talker.onnx`, `codec_decoder.onnx`, `prefix_embed.onnx`, `voices.f32` **bit-özdeş** (aynı SHA-256); `tail.onnx` yalnızca `clamp→where` yeniden yazımı nedeniyle 169 B farklı (anlamca aynı; yukarıdaki SHA-256 son hâl). Ölçüm betikleri: `02`(PyTorch), `05`(ORT), `07`(kalite), `08`(bellek), `11`(WASM/Node), `12`(WASM ASR), `13`(normalizer paritesi).

GitHub Actions kullanılmadı; her şey bu container'da çalıştırıldı. İndirmeler (≈6 GB çalışma dizini) iş sonunda silindi.
