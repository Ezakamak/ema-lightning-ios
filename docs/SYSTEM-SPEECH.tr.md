# Sistem sesi: "EMA Lightning – Türkçe" (1.3.0)

EMA Lightning, Apple **Speech Synthesis Provider** ses birimi eklentisi (`ausp`, `com.apple.AudioUnit`) içerir ve her zaman çevrimdışı bir Türkçe ses (`tr-TR`, kimlik `net.ekatech.ema-lightning-ios.voice.tr-TR.ema`) sunar. Kullanıcı açarsa indirilen Enpe (Hızlı), Neo, Seda, Ahenk, Okur ve Antalia sesleri de listeye girer (deneysel, varsayılan kapalı; bkz. `VOICEOVER-ALT-VOICES.tr.md`). Yerel motor eklenti sürecinde çalışır; uygulama kapalıyken de çalışır.

## Kullanım
1. Uygulamayı kur. 2. Ayarlar > Erişilebilirlik > Seslendirilen İçerik > Sesler > Türkçe > EMA Lightning veya Ayarlar > Erişilebilirlik > VoiceOver > Konuşma > Ses. 3. Uygulamada Ayarlar > "Sistem Sesi ve Erişilebilirlik": durum, rehberler ve dinleme testi.

Uygulama yalnızca herkese açık API'lerle gözlenebilen durumu (ses yüklü/kullanılabilir) bildirir; "seçili" demez, özel URL şeması kullanmaz.

## Davranış
SSML (`say-as`, `sub`, `break`, `mark`, `phoneme` metni okunur, `p`/`s`), simge/noktalama okunuşları, uzun metin bölümleme (kırpma yok), perde desteklenmez, ses/hız desteklenir. Kullanıcı sözlüğü App Group anlık görüntüsüyle eklentiye ulaşır; yoksa paketlenmiş sözlük kullanılır. Metin günlüğe yazılmaz/saklanmaz.

En yeni istek kazanır: iptal edilen okuma hemen susar, sonrakine ses veya işaret bırakmaz. Uzun metin kısa bir parçayla başlar, ilk ses bütün cümleyi beklemez. İndirilen ses silinmiş, bozuk, kilitli, belleğe sığmıyor ya da iOS eklentiyi kapattığında kullanımdaysa metni EMA okur. `provider-diagnostics.json` yalnızca sayı ve durum tutar.

## Durum
Linux'ta otomatik testler var. `ProviderAudioUnitTests` ses birimini simülatörde, uygulamanın sürecinde sürer; Linux'ta yazıldı, Mac veya CI'da çalıştırılmalı. Gerçek cihaz ve VoiceOver doğrulaması: **BLOCKED / NOT RUN**.

## Gizlilik
Ses motoruna gelen metin yalnızca bellekte işlenir: diske yazılmaz, günlüğe düşmez, ağa gönderilmez (eklentide ağ kodu yok; `scripts/check-repository.py` `URLSession`, `Network` içe aktarımı, `print`, `NSLog` ve `os_log` kullanımını yasaklar). App Group'ta telaffuz sözlüğü anlık görüntüsü, indirilen seslerin listesi ve dosyaları, bu seslerin çökme işareti ve metinsiz rapor durur. Eklentinin kendi `PrivacyInfo.xcprivacy` dosyası vardır (dosya zaman damgası API'si, gerekçe C617.1, izleme yok, toplanan veri yok).
