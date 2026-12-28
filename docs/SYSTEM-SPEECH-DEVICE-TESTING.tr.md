# Gerçek cihaz test planı (22 adım)

Durum değerleri: PASS / FAIL / BLOCKED / NOT RUN. Mevcut durum: **tümü NOT RUN** (cihaz erişimi yok; hiçbir adım doğrulanmış sayılmamalı).

| # | Adım | Durum |
|---|---|---|
| 1 | TestFlight sürümü 1.3.0 yükle | NOT RUN |
| 2 | Uygulamayı aç, Ayarlar > Sistem Sesi ve Erişilebilirlik durumunu oku | NOT RUN |
| 3 | Sesler listesinde "EMA Lightning – Türkçe" görünür | NOT RUN |
| 4 | Uygulama dinleme testi çalışır | NOT RUN |
| 5 | Uygulamayı zorla kapat, Seslendirilen İçerik'ten sesi dinle | NOT RUN |
| 6 | VoiceOver > Konuşma > Ses olarak seç | NOT RUN |
| 7 | VoiceOver ile ana ekranı gez; kısa öğelerde gecikme | NOT RUN |
| 8 | Uzun metin (Safari makalesi) Ekranı Seslendir | NOT RUN |
| 9 | Hız değiştir (düşük/yüksek) | NOT RUN |
| 10 | Ses seviyesi | NOT RUN |
| 11 | Duraklat/devam/iptal, hızlı öğe değiştirme | NOT RUN |
| 12 | Kullanıcı sözlüğü girişi ekle, eklentide yansıması | NOT RUN |
| 13 | Simge ve noktalama okunuşları | NOT RUN |
| 14 | SSML (say-as, sub, break) | NOT RUN |
| 15 | Büyük harfli sözcükler (ANKARA, TBMM) | NOT RUN |
| 16 | Uçak modu: çevrimdışı çalışır | NOT RUN |
| 17 | Düşük güç modu | NOT RUN |
| 18 | Arka planda bellek/jetsam (eklenti sonlanması) | NOT RUN |
| 19 | iPad düzeni, Dynamic Type | NOT RUN |
| 20 | Studio WASM motoru hâlâ varsayılan ve çalışıyor | NOT RUN |
| 21 | Apple önizleme EMA sağlayıcı sesini seçmiyor | NOT RUN |
| 22 | Cihaz yeniden başlatma sonrası ses listede | NOT RUN |
| 23 | Alternatif sesler (deneysel seçenek açık) VoiceOver listesinde; kapatınca kayboluyor | NOT RUN |
| 24 | Enpe ve Antalia ile VoiceOver: tepe bellek, ilk ses, üretim hızı çarpanı, kesinti | NOT RUN |
| 25 | Seçili alternatif sesin paketi silinince VoiceOver EMA ile konuşmayı sürdürüyor | NOT RUN |
| 26 | Eski sürümden güncelleme: indirilmiş paket yeniden indirme istemiyor | NOT RUN |
| 27 | Yeniden başlat, kilidi açmadan VoiceOver'ı dinle: EMA okuyor; kilit açılınca seçili alternatif ses birkaç saniyede dönüyor | NOT RUN |
| 28 | Alternatif sesle uzun metni 2 dakika duraklat, sürdür: kaldığı yerden devam ediyor, raporda beklenmedik kapanma yok | NOT RUN |

## Sesli kitap akışı — ek cihaz maddeleri (2026-12-18, hiçbiri çalıştırılmadı)

Yukarıdaki 22 adım (23–28 alternatif sesler için eklendi) değişmedi. Aşağıdakiler yeni Uzun metin / sesli kitap özelliği içindir.

| # | Madde | Durum |
| --- | --- | --- |
| A1 | Dosyalar'dan gerçek bir TXT (Türkçe karakterli), EPUB ve metin katmanlı PDF içe aktar; bölüm sırası/adları doğru | NOT RUN |
| A2 | Taranmış PDF anlaşılır hatayla reddedilir; parola korumalı PDF/DRM'li EPUB açılmaz | NOT RUN |
| A3 | VoiceOver: içe aktarma, gözden geçirme, ilerleme, duraklat/devam, tamamlanma duyuruları | NOT RUN |
| A4 | 10+ bölümlük kitap: işi başlat, uygulamayı zorla kapat, yeniden aç, "Kayıtlı işler"den devam et; tamamlanan parçalar korunmuş | NOT RUN |
| A5 | Arka plana geç / ekranı kilitle: iş duraklar, devam edince sürer | NOT RUN |
| A6 | Depolama neredeyse doluyken iş anlaşılır hata verir, yer açınca devam eder | NOT RUN |
| A7 | Birleşim yerlerini kulakla dinle: kelime kaybı/tekrar/kesilme/uzun sessizlik yok | NOT RUN |
| A8 | Tek WAV ve bölüm WAV'ları Müzik/Dosyalar'da açılıyor; M4A ve MP3 de açılıyor | NOT RUN |
| A9 | 1 saatlik kitap: süre, tepe bellek ve ısınma kaydı (cihaz, iOS sürümü ile) | NOT RUN |
| A10 | iPad düzeni, Dynamic Type XXXL, Reduce Motion, koyu mod: sesli kitap ekranları | NOT RUN |
