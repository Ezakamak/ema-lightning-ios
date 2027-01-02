# Ahenk Cep, Seda, Okur, Neo Axion Nano, Enpe Studio (2027-01-02)

Beş model isteğe bağlı indirilen ses olarak uygulamada. Hepsi yalnızca native ONNX Runtime ile okur (WebView ve WebAssembly gerekmez, Kilit Modu'nda
da çalışır), ağırlıkları yayıncıların **değiştirilmemiş** dosyalarıdır.

**Buradaki hiçbir sayı iPhone'dan değildir.** Ölçümler Linux x86-64'te (4 çekirdek, 2 iş parçacığı, sürüm derlemesi) yapıldı. Kulakla dinleme de
yapılmadı; UTMOS ve Whisper hata oranı otomatik tahminlerdir.

## Karşılaştırma

| | Neo Axion Nano | Seda | Ahenk Cep | Okur | Enpe Studio | *Enpe Turbo6 (eski)* |
|---|---|---|---|---|---|---|
| Sesler | 1 erkek | 1 kadın | 1 kadın | 1 erkek | Turbo6'nın aynı 9 sesi | 9 ses |
| Söyleyiş | doğal, neşeli, enerjik | 8 duygu + metne göre, fısıltı (4 duygu) | 7 duygu | yok | yok | yok |
| İndirme | 20,4 MB | 195,1 MB | 34,5 MB | 23,2 MB | 159,6 MB; Turbo6 varsa 105,4 MB | 87,7 MB |
| Örnekleme | 24 kHz | 22,05 kHz | 48 kHz | 48 kHz | 24 kHz | 24 kHz |
| VoiceOver | evet | evet | evet | evet | hayır (Turbo6 okur) | evet |
| Eklentide en yüksek özel bellek | 40 MB | 42 MB | 42 MB | 82 MB | – | 92 MB |
| Eklentide kısa öğede ilk ses | 22 ms | 43 ms | 130 ms | 67 ms | – | 162 ms |
| Eklentide uzun metinde ilk ses | 28 ms | 46 ms | 149 ms | 97 ms | – | 193 ms |
| Eklentide yükleme | 135 ms | 665 ms | 150 ms | 220 ms | – | 135 ms |
| Üretim hızı çarpanı (RTF) | 0,013 | 0,092 | 0,100 | 0,050 | 0,242 | 0,111 |
| CPU süresi (ölçüm turu) | 1,5 sn | 12,7 sn | 15,3 sn | 9,9 sn | – | 22,2 sn |
| Uygulamada 1.000 karakterde bellek | 39 MB | 202 MB | 73 MB | 86 MB | 213 MB | 129 MB |
| UTMOS22 (10 cümle) | 3,64 | 2,85 | 3,29 | 2,85 | 3,80 (kadin_1) | 3,54 (kadin_1) |
| Whisper WER / CER | %6,8 / %4,2 ¹ | %3,4 / %0,5 | %1,4 / %0,6 | %6,1 / %0,6 | %3,4 / %0,9 | %4,1 / %2,0 |
| Lisans (ağırlık) | Neo Axion OpenRAIL-M 1.0 | Apache-2.0 | CC BY 4.0 | CC BY 4.0 | Apache-2.0 | Apache-2.0 |

Aynı koşulda EMA: 56 MB (eşlenmiş), ilk ses 63 ms, RTF 0,055.

¹ Farkın neredeyse tamamı Whisper'ın tutarı "1.299,90 lira" diye rakamla yazmasından gelir; aynı modelin PyTorch kaydı %1,4 / %0,6.

Enerji tüketimi ölçülmedi; Linux'ta güvenilir bir karşılığı yok. CPU süresi en yakın göstergedir.

## Dosyalar nereden geliyor

Önce Hugging Face (sabitlenmiş 40 haneli revizyon), ulaşılamaz ya da dosya doğrulanmazsa `models.ekatech.net` (R2 `ekatech-voice-models`, bayt bayt aynı
kopya). Her dosyanın boyutu ve SHA-256'sı `VoicePack.swift` içinde; `scripts/voicepack/voices-pack.json` ve `check_pack_catalog.py` ikisini karşılaştırır.
Kopyayı `scripts/voicepack/mirror_to_r2.py` yükler ve geri okuyup doğrular (2027-01-02'de 22 dosyanın 22'si doğrulandı).

- **Neo** yalnızca PyTorch için yayımlandı. Ağın yapısını anlatan iki küçük ONNX dosyası (109 KB) uygulamayla gelir; büyük ağırlıkları
  `model.safetensors` içindeki yerinden okurlar. Çıktı, ağırlıkları içine alan dışa aktarımla bit bit, PyTorch ile 98–105 dB SNR aynıdır.
- **Seda**'nın kodlayıcısı harf sürelerini hesaplar ama vermez. Kelime işaretçileri için bu ara değer yükleme sırasında çıktı olarak adlandırılır
  (`ema_model.c`, `extra_output`); dosya değişmez.
- **Enpe Studio** ve Turbo6 aynı `vocos_spec.onnx` dosyasını kullanır (SHA-256 `df32f995…`). İkinci paket kurulurken dosya doğrulanır ve sabit bağla
  (hard link) paylaşılır: bir kez iner, diskte bir kez durur. Her paket tek başına tamdır; biri silinince öteki bozulmaz.

## FP32, FP16, INT8

Karşılaştırma için üretilen biçimler `scripts/research/five-voices/build_packs.py` ve `convert.py` ile yeniden yapılabilir; uygulama bunları **kullanmaz**.

| Model | Biçim | Boyut | UTMOS | WER | Karar |
|---|---|---|---|---|---|
| Neo | FP32 | 20,7 MB | 3,64 | %6,8 ¹ | **kullanılan** |
| Neo | INT8 | 7,0 MB | 2,39 | %23,1 | Ret: süre tahmini bozuldu, aynı metin 59 yerine 80 sn sürdü. Yalnızca ön ağ INT8 olunca da aynı (2,50). |
| Seda | FP32 | 195 MB | 2,85 | %3,4 | **kullanılan** (yayıncının dosyası) |
| Seda | BERT INT8 | 107 MB | 3,03 | %2,7 | Kayıp ölçülmedi. Yayıncı sunmadığı için kendi barındırmamız gerekir; indirmeyi küçültmek için hazır aday. |
| Ahenk | FP32 | 34,5 MB | 3,29 | – | **kullanılan**: dosyadan eşlendiği için eklentide en az belleği ister |
| Ahenk | FP16 | 17,4 MB | 3,29 | %1,4 | Ses aynı, ama ağırlıklar yüklerken belleğe açılır |
| Ahenk | INT8 | 13,3 MB | 3,23 | %4,1 | Ret |
| Okur | FP16 (saklama) | 23,2 MB | 2,85 | %6,1 | **kullanılan** (yayıncının tek ONNX biçimi) |
| Okur | FP32 | 43,1 MB | aynı değerler | – | Eklentide 57 MB, FP16'da 82 MB; kazanç kendi barındırmaya değmedi |
| Okur | INT8 | – | – | – | Nicemleyici geçersiz bir grafik üretti, kazanç da %10'du |
| Enpe Studio | FP32 | 159,6 MB | 3,57 (6 ses ort.) | %3,4 | **kullanılan** (yayıncının dosyası) |
| Enpe Studio | INT8 | 87,9 MB | 3,55 (6 ses ort.) | %2,7 | Fark ölçüm gürültüsünde, 1,8 kat hızlı. Yayıncı sunmaz; küçültme istenirse aday. |

Studio'nun yapılandırması 2,0, yayıncının demosu 1,65 kılavuzluk (CFG) kullanır ve her adımda ağı iki kez çalıştırır. Ölçümde bunun yararı görülmedi
(kadin_1: CFG'siz 3,80, CFG 1,65 ile 3,67, CFG 2,0 ile 3,72; INT8'de WER %2,7'ye karşı %5,4). Uygulama CFG'siz okur, süre yarıya iner.
`EnpeEngine.studioGuidance` değiştirilirse ikinci geçiş çalışır. Turbo6'nın altı ses ortalaması 3,42; Studio ses başına +0,04 ile +0,26 arasında yüksek.

## Metin ön uçları

Her modelin kendi normalizasyonu kullanılır. Kullanıcının telaffuz düzeltmeleri önce uygulanır.

| Model | Ön uç | Yayıncının koduyla karşılaştırma |
|---|---|---|
| Ahenk | trnorm (Python) → `AhenkNormalizer.swift` | 1.281/1.281 ve ek derlemde 3.848/3.848 aynı |
| Okur | `frontend-rs` (Rust) → `Native/EMANormalizerFFI/src/okur`, normalizer-tr 0.4.0 | 1.281/1.281 ve 3.848/3.848 aynı |
| Seda | normalizer-tr 0.8.0 (Rust), sedalib adımları, BERT sözcük parçaları → `SedaFrontend.swift` | 1.281/1.281 ve 3.848/3.848 aynı |
| Neo | NeoNorm v2 + NeoG2P v6 (Python) → `NeoFrontend.swift` | Aslın hata vermediği bütün metinlerde aynı |

- Neo'nun Python kodu 1.281 metnin 146'sında istisna fırlatır (ör. `192.168.1.1`, `32.13.2026`, yirmi haneli sayı). Port bunları okur.
- sedalib normalizer-tr 0.8 ve üstünü ister. Her sürüm bağımlılıklarını tam sürüme sabitlediği için EMA (0.4.0) ve Yazgı (0.7.0) ile aynı derlemeye
  girebilen en yeni sürüm 0.8.0'dır.
- Ses karşılaştırması: aynı gürültüyle Python hattına karşı 76–85 dB SNR (`FiveVoicesTests.testAudioMatchesThePythonPipelines`).

## VoiceOver

Dört yeni ses de eklentiye girdi, çünkü hepsi zaten sunulan Enpe'den az bellek ister ve daha erken başlar. Kimlikler değişmez:
`net.ekatech.ema-lightning-ios.voice.tr-TR.` + `neo.neo`, `seda.seda`, `ahenk.ahenk`, `okur.okur`. Eski kimliklere dokunulmadı. Seçenek eskisi gibi varsayılan kapalıdır.

- **Enpe Studio neden yok:** RTF'si Turbo6'nın iki katı, belleği uygulamada 213 MB. VoiceOver'da hız önemlidir, aynı dokuz ses Turbo6 ile zaten var.
- Sistem sesi her zaman doğal söyleyişle okur; duygu seçimi uygulamanın içindir.
- Yükleme eşiği, ölçülen tepenin %20 üstüdür (`SpeechEngineStore.measuredMemory`). Çökme koruması, bellek baskısı, kilitli cihaz ve iptal davranışı
  ortak koddan gelir ve yeni seslerle de test edildi (`FiveVoicesTests`).
- Tek harf, işaret, emoji, sayı, para, saat, yabancı sözcük ve adres gibi 19 kısa öğe her seste duyulur ses üretir ve EMA'ya düşmez.

## Duygu ve söyleyiş ne kadar belirgin?

Dört cümle, iki tohum; doğal okumaya göre perde (F0), süre ve düzey değişimi:

- **Neo:** neşeli +%4,5 perde, enerjik +%7,7.
- **Ahenk:** kızgın +%7, şaşkın +%8, neşeli +%5, üzgün −%6 perde ve +%6 süre, sakin +%7 süre.
- **Seda:** fısıltı açıkça farklı (ötümlü oran 0,86 → 0,63, −5,4 dB). Sakin +%11 süre, üzgün +%6 süre. Mutlu, kızgın ve şaşkın bu ölçülerde tohum
  gürültüsünden ayrılmıyor; tınıda fark olup olmadığını ancak dinlemek gösterir.

Ahenk'in kartı "laughter" stilinin eğitilmediğini söyler, sunulmaz. Neo'nun kayıttan çalınan gülme ve iç çekme klipleri alınmadı.

## Lisanslar

- **Neo (OpenRAIL-M 1.0):** ticari kullanım serbest. "Neo Axion Nano — Northeasterly One" atfı indirmeden önce, ses sayfasında ve bu sesle okunmuş bir
  kayıt ya da kitap paylaşılırken görünür. LICENSE, ATIF.md ve NOTICE ağırlıklarla birlikte iner. Ek A kısıtları onay ekranında ve lisans metninde.
- **Ahenk, Okur (CC BY 4.0), Seda (Apache-2.0 + Ahenk TTS atfı), Enpe (Apache-2.0):** atıf, lisans ve model kartı `App/Resources/EMA/licenses` içinde.
- Bütün onay ekranları sesin yapay olduğunu söyler. Bunlar hukuki görüş değildir.

## Cihazda bakılacaklar (BEKLEYEN)

1. Her sesle VoiceOver: kısa öğeler, hızlı kaydırma, kilitli ekran; ardından Tanılama'daki bellek tepesi, ilk ses ve üretim hızı.
2. Seda'nın 117 MB'lık BERT dosyasının eşlenmiş sayfalarının iOS'in sınırına sayılmadığı.
3. Dinleme: telaffuz, duyguların gerçekten duyulup duyulmadığı, Studio'nun Turbo6'dan ayırt edilip edilmediği.
4. Isınma ve pil; uzun kitapta Studio.
