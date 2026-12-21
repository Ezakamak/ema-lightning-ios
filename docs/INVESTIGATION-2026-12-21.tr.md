# Destek bildirimi incelemesi — 2026-12-21

**Bildirim:** Bir kullanıcı alternatif sesleri indirebiliyor. Ancak bu sesler VoiceOver sistem sesleri arasında görünmüyor ve uygulama içinde hiçbir ses modeli çalışmıyor. Sahibin cihazında uygulama sorunsuz çalışıyor.

**Kapsam:** Bu inceleme kullanıcıdan cevap gelmeden yapıldı. Fiziksel cihaz ve VoiceOver denemesi yok (BLOCKED). Aşağıda her madde kanıt düzeyiyle işaretli; doğrulanmamış hiçbir madde kesin teşhis değildir.

## 1. "Alternatif sesler VoiceOver'da yok" — tasarım gereği (kesin, kodla doğrulandı)

- Extension (`EMASpeechProviderAudioUnit.speechVoices`) yalnızca `EMA Lightning – Türkçe` sesini bildiriyor.
- Paketler uygulamanın kendi `Application Support/EMA/Voices` klasörüne iniyor, App Group'a inmiyor. Extension bu klasöre erişemez.
- Enpe ve Antalia WKWebView/WASM ile çalışıyor; extension'da WebKit yasak (`check-repository.py`).
- Arayüz bunu söylemiyordu. **Düzeltildi:** Ayarlar ▸ Alternatif sesler alt notu artık "şimdilik yalnızca uygulama içinde" diyor.
- Native taşıma planı ayrı yürüyor (P0–P8).

## 2. "Uygulama içinde hiçbir ses çalışmıyor" — ortak katman

Store build'inde EMA, Enpe ve Antalia aynı yoldan geçiyor:

`NWListener` 127.0.0.1 → görünür `WKWebView` → `ort-wasm-simd-threaded.wasm`

Core ML yalnızca önizleme build'lerinde var. Üç motorun aynı anda düşmesi bu ortak katmana işaret ediyor.

| Aday | Kanıt düzeyi | Ne yapıldı |
|---|---|---|
| **Kilitleme Modu → WebAssembly yok** | Belirti yeniden üretildi: Chromium'da WebAssembly kaldırılınca istek 38 ms'de yalnızca `WebAssembly is not defined` ile düştü. WebKit bug 273824'e göre iOS 17.4'ten beri Kilitleme Modu uygulama WebView'larında WASM'ı kapatıyor; uygulama hariç tutulsa bile. Kullanıcı cihazında **doğrulanmadı**. | `bridge.js` Worker başlatmadan önce WebAssembly ve SIMD kontrolü yapıyor; yoksa `EMA_WASM_UNAVAILABLE` kodlu hata veriyor. Hata kartı ne yapılacağını söylüyor (`EngineFailureAdvice`). Regresyon testleri yazıldı. |
| **Yavaş cihazda zaman sınırları** | **Kod hatası, kesin:** tek isteğin 180 s genel sınırı sesin *çalınmasını da* kapsıyordu. Sentez aşaması da metin uzunluğundan bağımsız sabit 90 s idi. Referans: sahibin iPhone 15 Pro ölçümü 2.713 karakter Enpe için ≈2 dk. Bu kullanıcının tetiklediği **doğrulanmadı**. | Genel sınır metinle büyüyor ve oynatmadan önce duruyor. Oynatma zamanlayıcısı ses süresi + 30 s. Worker'lar ilerleme gönderiyor ve aşama zamanlayıcısı ilerlemeyle sıfırlanıyor. Antalia sentezi kendi aşamasına taşındı (önceden "normalleştirme" altında koşuyordu). |
| WebContent sürecinin bellekten öldürülmesi | Mümkün: düşük RAM'li cihaz, ya da VoiceOver sesi olarak EMA extension'ı aynı anda belleği tutuyor. Hiç ölçülmedi. | Hata kartı tavsiyesi eklendi. Kök neden için cihaz raporu gerekli. |
| VPN, içerik filtresi ya da MDM'nin loopback'i kesmesi | Mümkün, kanıt yok. | Bağlantı düzeyindeki `NSURLErrorDomain` kodları için hata kartı tavsiyesi eklendi. "Yerel HTTP 404" bilerek bağlantı hatası sayılmadı. |
| iOS 17.x'te eksik JS veya WASM özelliği | **Elendi.** `wasm-tools` ile ikili dosya incelendi: threads/atomics, bulk-memory, sign-extension ve sat-float-to-int gerekiyor; exceptions, relaxed-simd, memory64 ve tail-call gerekmiyor. Hepsi iOS 17 WebKit'inde var. ORT'deki `Float16Array` gibi yeni API'ler özellik kontrolünün arkasında. | — |
| Eski sürümden güncelleme (pinler, anahtarlar) | **Elendi.** Enpe/Antalia ad, boyut ve SHA-256 pinleri ilk eklendikleri commit'ten beri değişmedi. Seçim anahtarları ancak paket kuruluysa geri yükleniyor. | — |
| WebKit host'unun bağlı olmaması | Kodda dayanak yok: sekme çubuğu her yerleşimde var. | — |
| Telaffuz sözlüğü kuralı bütün isteği düşürüyor | **Elendi.** JS sınırları (128/256) Swift doğrulamasından (64/128) gevşek; kural sayısı sınırına aday seçimi nedeniyle ulaşılmıyor. | — |

## 3. VoiceOver'da EMA'nın kendisi (bildirimden belli değil)

- Apple belgelerine göre `AVSpeechSynthesisProviderVoice.version` "sistem davranışını etkilemez". Sabit `67072` veya `1.3.0` değerinin önbelleği bozduğu hipotezi zayıf; değiştirilmedi.
- Apple örneğine göre sistemin ses listesini yenilemesi 30 saniyeye kadar sürebilir. Topluluk bildirimlerine göre ilk kurulumda yeniden başlatma gerekebilir (eSpeak NG #1291). Uygulama her açılışta `updateSpeechVoices()` çağırıyor.
- Cihaz dili Türkçe değilse ses yalnızca Türkçe başlığı altında görünür.

## 4. Yeni ve değişen testler

- `Packages/SpeechCore/Tests/SpeechCoreTests/EngineFailureAdviceTests.swift`: Linux'ta da çalışıyor.
- `tests/test_offline_engine.py`: ilerleme olayları ve WebAssembly'siz sayfanın reddi. Eski `bridge.js` ile **başarısız oluyor**.
- `tests/test_alt_voices_browser.py`: Enpe ve Antalia, gerçek bridge ve Worker üzerinden; aşama sırası ve ilerleme olayları.
- `tests/test-antalia-pipeline.mjs`: kancalar yalnızca gözlemliyor, ses birebir aynı.
- `IntegrationTests/EMAIntegrationTests.swift`: WASM'sız gerçek WKWebView ve hata kartı tavsiyesi.
  - Bu sınıf daha önce hiçbir CI job'ında çalışmıyordu; artık simülatör job'ında çalışıyor.
