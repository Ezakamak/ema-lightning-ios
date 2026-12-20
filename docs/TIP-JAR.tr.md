# Gönüllü bahşiş (StoreKit 2)

EMA Lightning ücretsizdir. Ayarlar ekranının en altındaki **EMA Lightning’i Destekle** satırı, yalnızca dokunulduğunda
üç tüketilebilir (Consumable) bahşiş ürününü gösteren yerel bir sayfa açar. Bahşiş hiçbir özelliği açmaz, rozet, abonelik
veya ayrıcalık vermez. Ana ekranda, açılışta, bildirimle veya hatırlatmayla destek istenmez.

| Ürün kimliği | Başlık (kurumsal site ile aynı) | Görsel (asset catalog) |
| --- | --- | --- |
| `com.ekatech.emalightning.tip.small` | Eka’ya Çay Ismarla | `SupportTipSmall` ← `ekatech-corporate/site/kreosus-site-30-640.webp` |
| `com.ekatech.emalightning.tip.medium` | Eka’ya Ses Ver | `SupportTipMedium` ← `kreosus-site-150-640.webp` |
| `com.ekatech.emalightning.tip.large` | Eka’nın Anılarını Ölümsüzleştir | `SupportTipLarge` ← `kreosus-site-500-640.webp` |

Görseller yeniden üretilmedi; 640 px özgün dosyalar yalnızca 128 px (@2x) ve 192 px (@3x) JPEG'e küçültüldü (toplam ≈38 KB).
Fiyatlar her zaman `Product.displayPrice` ile App Store'dan gelir; ürün yüklenemezse fiyat ve satın alma düğmesi gösterilmez.

## Kod

* `App/Features/Support/TipJarStore.swift`: ürün yükleme (yalnızca sayfa açıkken), satın alma, doğrulama, `finish()`,
  `Transaction.updates` dinleyicisi (açılışta başlar, ağ isteği yapmaz), aynı anda tek satın alma.
* `App/Features/Support/TipJarView.swift`: sayfa; Apple'ın `PurchaseAction` onay ekranı.
* `StoreKit/EMALightning.storekit`: yerel test yapılandırması, şemanın Run eylemine bağlı. Fiyatlar burada yalnızca
  test değeridir; gerçek fiyatlar App Store Connect'tedir. Release/TestFlight derlemeleri bu dosyayı kullanmaz.
* Testler: `IntegrationTests/TipJarStoreKitTests.swift` (SKTestSession), `AccessibilityUITests.testSupportRowIsAtTheBottomOfSettingsAndOpensAnAccessibleTipSheet`.

## App Store Connect'te elle yapılacaklar

1. Üç ürünün her biri için: Türkçe (ve istenirse İngilizce) görünen ad + açıklama, fiyat, **İnceleme için ekran görüntüsü**
   (tip sayfasının satın alma öncesi hali; iPhone ekran görüntüsü yeterli) ve inceleme notu girilmeli. Durum
   "Ready to Submit" olmalı.
2. Ürünler **ilk kez** uygulama sürümüyle birlikte gönderilmeli: sürüm sayfasında "In-App Purchases and Subscriptions"
   bölümünden üçü de seçilmeli. Aksi halde inceleme ekibi ürünleri göremez ve canlıda ürünler yüklenmez.
3. Paid Apps Agreement (Ücretli Uygulamalar Sözleşmesi), vergi ve banka bilgileri "Active" olmalı; değilse ürünler
   sandbox dışında yüklenmez.
4. App Privacy: satın alma işlemini Apple yürütür, uygulama satın alma verisi toplamaz/saklamaz; mevcut beyan değişmez.
5. Sandbox test hesabıyla TestFlight derlemesinde üç ürün en az bir kez satın alınmalı (cihaz doğrulaması henüz yapılmadı).

### Önerilen Review Notes

> EMA Lightning is completely free. Settings ▸ "EMA Lightning’i Destekle" (last row) opens an optional tip jar with three
> consumable In-App Purchases (com.ekatech.emalightning.tip.small/medium/large). Tips are voluntary developer support under
> guideline 3.1.1; they unlock no features, content, badges or subscriptions, and the app behaves identically with or without
> a tip. The tip sheet is never shown automatically. No external payment links remain in the app.
