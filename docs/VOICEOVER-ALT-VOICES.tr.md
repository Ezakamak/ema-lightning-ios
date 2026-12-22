# Alternatif sesleri VoiceOver'a taşıma — plan

**Durum:** P0 sürüyor. Bu iş ürün davranışını henüz değiştirmedi; extension yalnızca `EMA Lightning – Türkçe` sesini sunuyor.

**Neden ayrı bir iş?**
- Extension'da WebKit yasak, ama Enpe ve Antalia bugün WKWebView/WASM ile çalışıyor.
- Paketler extension'ın göremediği uygulama sandbox'ında duruyor.
- Extension'ın bellek sınırı belgelenmemiş ve ölçülmemiş.

## Mimari kararı

Bütün işlem extension içinde ve native yapılacak. Metin ön yüzü ile DSP Swift'e taşınacak; ağlar, extension'da zaten bulunan ONNX Runtime 1.30 C API ile çalışacak.

- Extension'da JavaScriptCore kullanılmayacak. JIT'siz yorumlayıcıda iSTFT ve ön yüz, VoiceOver'ın gecikme hedefi için fazla yavaş kalır; ayrıca "çevrimdışı, UI'sız, kayıtsız" kuralının denetimi zorlaşır.
- Gömülü JS hatları (`alt/enpe-*.js`, `alt/antalia-*.js`) referans olarak kalacak. Native kodun parity testleri, bu JS hatlarının Node/WASM çıktısına karşı yazılacak.

## Parçalar

| # | İş | Doğrulama |
|---|---|---|
| P0 | Bu plan; paket indirme betikleri (`fetch_antalia.py`, `fetch_enpe.py`); JS referans çıktıları | Betikler SHA-256 ile doğruluyor |
| P1 | `CEMACore`'a adlandırılmış float/int64 giriş-çıkışlı genel ORT oturum API'si (EMA yoluna dokunmadan) | Linux'ta gerçek modellerle Swift testi |
| P2 | Enpe Swift hattı: otomatik noktalama, normalleştirme, cümle bölme, telaffuz, mulberry32 gürültüsü, 6 adımlı akış, Vocos iSTFT, 24→48 kHz | JS çıktısına karşı SNR eşiği |
| P3 | Antalia Swift hattı: ön yüz (1.139 satır JS + `frontend-data.json.gz`), TorchRandn, süreler, iSTFT 2048, OutputChain | Yayımlanmış referans WAV'lara ve JS'e karşı SNR (JS: 67–71 dB) |
| P4 | Paket deposunu App Group container'ına taşıma; eski `Application Support/EMA/Voices` göçü | Göç testleri, yarım göç ve disk dolu senaryoları |
| P5 | Extension: kurulu paketlerden dinamik `speechVoices`; ses kimliğine göre motor; bellekte tek model; işaretçiler | Simülatörde AU testi |
| P6 | Uygulama: indirme ve silme sonrası `updateSpeechVoices()`; Ayarlar metinleri | UI testi |
| P7 | `check-repository.py` kuralları, `verify-ipa.py` App Group entitlement kontrolü, Linux parity job'ı | CI |
| P8 | **Cihaz kapısı:** bellek, ilk-ses süresi, RTF, VoiceOver dinleme testi | BLOCKED: cihaz gerekiyor; TestFlight ile sahip yapacak |

Cihaz ölçümü yapılmadan alternatif sesler sistem sesi olarak yayınlanmaz.

## Durum (2026-12-22)

P0–P7 kodda. P8 yapılmadı: hiçbir iPhone'da bellek, ilk ses süresi veya VoiceOver dinlemesi ölçülmedi. Bu yüzden seçenek **varsayılan kapalı** ve "Deneysel" etiketli (Ayarlar > Alternatif sesler > "İndirilen sesleri VoiceOver'da göster").

- **Doğruluk (Linux):** 1.264 metinde iki ön yüzün çıktısı JavaScript ile aynı. Antalia sesi JS'e karşı 87–91 dB SNR. Enpe INT8 grafikleri WebAssembly ve yerel çekirdekte farklı yuvarlandığı için JS de yerel ONNX Runtime'da çalıştırılıp karşılaştırıldı: dört örneğin üçü 113 dB üstü, biri 31 dB. Son basamaktaki fark JS'in kendisini de 8 dB'ye düşürebiliyor, yani düşük değer tek başına hata göstermez.
- **Sayılar:** Enpe sayı ve kısaltmaları cümle bölmeden önce açar (`spellOutTr` / `EnpeText.spellOut`); iki dosyadaki kurallar birlikte değişmeli.
- **Bellek:** aynı anda tek model yüklü. Yüklemeden önce kalan pay `2 × paket boyutu + 40 MB` değilse EMA okur (Enpe ≈ 207 MB, Antalia ≈ 100 MB). Linux'ta yalnız model yükleme: Enpe 118 MB, Antalia 52 MB. Eşik tahmindir; P8'de ölçümle düzeltilecek.
- **Sessizlik koruması:** paket silinmiş, bozuk, sığmıyor veya üretim hata veriyorsa metni EMA okur. Neden, "Son okuma ölçümü"nde yazar.
- **Kimlikler:** `net.ekatech.ema-lightning-ios.voice.tr-TR.enpe.<ses>` ve `….antalia.antalia_erkek`. Değişirse kullanıcının VoiceOver seçimi sıfırlanır.

### P8 için cihazda bakılacaklar

1. Seçeneği aç; seslerin VoiceOver > Konuşma listesinde çıktığını doğrula.
2. Her iki sesle kısa ve uzun metin okut; ardından Sistem Sesi ekranındaki "Son okuma ölçümü"nü kaydet: okuyan ses, tepe bellek, ilk ses, üretim hızı çarpanı (1'in altında olmalı), kesinti.
3. Hızlı kaydırırken iptal, cihaz kilitliyken okuma, ses seçiliyken paketi silme.
