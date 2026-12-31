EMA Lightning iOS: bundled real ONNX model, Turkish normalizer and CPU/WASM runtime. No model download or API key is needed. EMA is the default engine; Apple speech is an explicit alternative.

Gerçek EMA ONNX modeli, Türkçe normalizer ve CPU/WASM çalışma zamanı IPA içindedir. Varsayılan motor EMA’dır; Apple sesi ayrı alternatiftir.

Physical iPhone airplane-mode, listening quality and performance tests remain pending. This is not a device-verified finished release. See docs/TESTING.md and the Actions test results.

IPA is unsigned and requires your own signing/provisioning. Verify SHA256SUMS. Source installation: docs/INSTALL.tr.md and docs/INSTALL.en.md. Full dependency/license provenance: docs/DEPENDENCIES.md and the attached license archive.

## 1.5.1 (40.1)

TR: VoiceOver ile gezinmek kolaylaştı. Kaydırırken artık önce üstteki Geri düğmesi, sonra sayfa, en son okuma düğmeleri gelir. Yeni bir ekran açıldığında VoiceOver Geri düğmesinden başlar. Sesler ekranında ses adının olduğu düğme artık okunmaz. Yazgı seslerinin yalnızca uygulama içinde okuduğu da indirmeden önce yazıyor.

EN: Moving around with VoiceOver is easier. Swiping now begins with the Back button at the top, then the page, and the reading controls last. A new screen begins at its Back button. On the page of the voices the button with the name of the voice is no longer read. The app also says before the download that the Yazgı voices read inside the app only.

## 1.5.0 (39.1)

TR: VoiceOver'da indirilen Enpe AI ve Antalia-2 Mini sesleri artık kendi sesleriyle konuşur; önceki sürümde yerlerine EMA okuyordu. Bu sesleri uygulamada Ayarlar > VoiceOver'da kullan sayfasından açabilirsin. Bellek yetmezse cümleyi yine EMA okur.

EN: The downloaded voices Enpe AI and Antalia-2 Mini now speak with their own sound in VoiceOver; in the previous version EMA read in their place. Switch them on in the app under Settings > VoiceOver’da kullan. If memory runs short, EMA still reads the sentence.

## 1.4.1 (36.1)

TR: Uygulama baştan tasarlandı. Yazdığın sayfa aynı zamanda dinlediğin sayfa: okunan cümle öne çıkar, bir cümleye dokununca okuma oradan sürer. Düğmeler her ekranda altta, aynı yerde. Kayıtlar ve kitaplar tek bir Kitaplık'ta, kaldıkları yerden sürer. Okuma hızı, uyku zamanlayıcısı ve kilit ekranı denetimleri eklendi. Kilit Modu açıkken de EMA, Enpe AI ve Antalia uygulama içinde konuşur. Kayıtların, kitapların, sözlüğün ve ayarların güncellemede korunur.

EN: The app has been designed anew. The page you write on is the page you listen to: the sentence being read stands out, and a touch on a sentence goes on from there. The controls lie at the bottom of every page, always in the same place. Recordings and books share one library and go on where you stopped. New: reading speed, sleep timer, lock screen controls. With Lockdown Mode on, EMA, Enpe AI and Antalia speak in the app as well. Recordings, books, dictionary and settings are kept.

Physical-device validation is pending / Gerçek cihaz doğrulaması bekliyor.

## 1.3.0

EN: Adds the offline Turkish system voice "EMA Lightning – Türkçe" that can be chosen for Spoken Content and VoiceOver, a Settings section that shows whether the voice is installed, and Uppercase word reading. Pitch is not supported by the voice.

TR: Seslendirilen İçerik ve VoiceOver için seçilebilen çevrimdışı Türkçe sistem sesi "EMA Lightning – Türkçe", sesin kurulu olup olmadığını gösteren bir Ayarlar bölümü ve büyük harfli sözcük okuma eklendi. Ses perdeyi desteklemez.

Physical-device validation is pending / Gerçek cihaz doğrulaması bekliyor.

