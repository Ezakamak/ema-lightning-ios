# EMA Studio: oluşturma, geçmiş ve paylaşım

Oluştur ekranına metni yazıp **Oku**'ya dokunun. Uzun metinlerde karakter sınırıyla uğraşmazsın: metin arka planda otomatik olarak bölümlere ayrılır, her bölüm EMA'nın güvenli istek sınırı içinde seslendirilir ve sesler tek kayıtta birleştirilir (ilerleme “Parça n / m” olarak görünür; **Durdur** işlemi iptal eder). Kitap uzunluğundaki metinler ve dosya aktarımı (TXT/EPUB/PDF), bölüm yönetimi, duraklatıp sürdürme ve bölüm bazlı dışa aktarma için ‘Uzun metin / sesli kitap…’ kullanılır. Gerçek EMA
sesi cihazda oluşturulur; metin ve WAV kaydı otomatik olarak yerel geçmişe
kaydedilir. Önizleme oynatması durdurulsa bile tamamlanmış ses geçmişte kalır.
Apple sesi Ayarlar'dan açıkça seçilebilen bir önizlemedir; EMA arşivine girmez.

Geçmiş'te arama yapın, bir kaydı açın, dinleyin, konum değiştirin, yeniden
adlandırın veya silin. Ayarlar'dan tüm kayıtları silebilirsiniz. Metin ve ses
geçmişi kişisel içeriktir; uygulama bunları geliştiriciye göndermez. iOS cihaz
yedeklemeleri sistem ayarlarınıza tabidir. Uygulamayı kaldırmak yerel arşivi siler.

- **MP3:** gerçek 128 kbps mono MP3. Kodlayıcı cihazda çalışır; internet gerekmez.
- **MP4:** H.264/AAC, 720×1280 (9:16), 12 fps; logo ve ses süresince ilerleyen
  metin kartları. EMA kelime zaman damgaları üretmediğinden cümle/kısa ifade
  süreleri karakter uzunluğuna göre yaklaşık hesaplanır. Kesin kelime hizalama
  veya ses tanıma yapıldığı iddia edilmez. Video içinde metin kalıcı olarak yer alır.

MP3/MP4'e dokununca hazırlık başlar ve iOS paylaşım ekranı açılır. WhatsApp,
Instagram veya Dosyalar gibi hedefleri iOS ve yüklü uygulamalar belirler;
hedef platformun boyut/süre sınırlamaları ve dosyayı yeniden kodlaması mümkündür.
Belli bir uygulamaya otomatik gönderim yapılmaz. Export iptal edilebilir.
Arka plana geçiş sürmekte olan export'u iptal eder; yarım dosya paylaşılmaz.
Geçici paylaşım dosyaları sonraki açılışlarda 24 saat sonra temizlenir.

**Geliştirici Modu** varsayılan olarak kapalıdır. Ayarlar'dan açıldığında
Oluştur ekranında 20 aşama, süreler ve ayrıntılı loglar görünür. Tanılama raporu
metin/ses içermemeye devam eder; geçmiş ve MP4 içeriği bundan farklı olarak
kullanıcının özellikle sakladığı/paylaştığı içeriktir.

Yeni kod Apache-2.0; ayrı JavaScript MP3 bileşeni LGPL-3.0'dır. Tam kaynak
arşivi ve değiştirme talimatları IPA içinde MP3/ altında, lisans ekranından
kaynak arşivi paylaşılabilir. Ayrıntılar: DEPENDENCIES.md.

## Uzun metin / sesli kitap

Oluştur ▸ metin seçenekleri (⋯) ▸ **Uzun metin / sesli kitap…**

1. **İçe aktar:** Dosyalar'dan TXT, EPUB veya metin katmanı olan PDF seç ya da metin yapıştır. Parola/DRM korumalı dosyalar açılmaz; taranmış PDF'ler için OCR yoktur ve boş kitap oluşturulmaz.
2. **Gözden geçir:** Bölümleri, başlıkları ve metni düzenle. PDF'lerde içindekiler, sayfa numaraları, altbilgiler ve çok sütunlu sayfalar okuma sırasını bozabilir.
3. **Oluştur:** Metin ≤600 karakterlik parçalara (paragraf → cümle → söz öbeği sınırlarında) bölünür; her parça sırayla seslendirilir ve diske yazılır. Duraklat/Devam et destekli; uygulama kapanırsa kayıtlı iş listeden sürdürülür. iOS arka planda sınırsız çalışmayı garanti etmez: uygulama arka plana geçince iş duraklatılır, biten parçalar korunur.
4. **Çıktı:** tek WAV olarak Geçmiş'e eklenir (oradan WAV/M4A/MP3/MP4 paylaşılabilir) veya bölümler numaralı ayrı WAV dosyaları olarak paylaşılır. Parça birleşimlerinde kenar sessizlikleri kırpılır ve cümle/paragraf araları 0,15 / 0,55 sn olur. Geçmişte kitap için yalnızca ilk ~900 karakter saklanır.

Sınırlar: 4 GB üstü WAV üretilmez (≈12 saat; bölümleri ayrı verin). Metin zamanlaması (MP4) yaklaşıktır.
