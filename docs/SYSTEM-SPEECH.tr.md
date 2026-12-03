# Sistem sesi: "EMA Lightning – Türkçe" (1.3.0)

EMA Lightning, Apple **Speech Synthesis Provider** ses birimi eklentisi (`ausp`, `com.apple.AudioUnit`) içerir ve çevrimdışı tek bir Türkçe ses (`tr-TR`, kimlik `net.ekatech.ema-lightning-ios.voice.tr-TR.ema`) sunar. Yerel motor eklenti sürecinde çalışır; uygulama kapalıyken de çalışır.

## Kullanım
1. Uygulamayı kur. 2. Ayarlar > Erişilebilirlik > Seslendirilen İçerik > Sesler > Türkçe > EMA Lightning veya Ayarlar > Erişilebilirlik > VoiceOver > Konuşma > Ses. 3. Uygulamada Ayarlar > "Sistem Sesi ve Erişilebilirlik": durum, rehberler ve dinleme testi.

Uygulama yalnızca herkese açık API'lerle gözlenebilen durumu (ses yüklü/kullanılabilir) bildirir; "seçili" demez, özel URL şeması kullanmaz.

## Davranış
SSML (`say-as`, `sub`, `break`, `mark`, `phoneme` metni okunur, `p`/`s`), simge/noktalama okunuşları, uzun metin bölümleme (kırpma yok), perde desteklenmez, ses/hız desteklenir. Kullanıcı sözlüğü App Group anlık görüntüsüyle eklentiye ulaşır; yoksa paketlenmiş sözlük kullanılır. Metin günlüğe yazılmaz/saklanmaz.

## Durum
Gerçek cihaz ve VoiceOver doğrulaması: **BLOCKED / NOT RUN**.
