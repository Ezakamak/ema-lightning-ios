# App Store görselleri

GitHub → Actions → **App Store pictures** → **Run workflow**.

1. `upload` kapalı çalıştır. İş akışı uygulamayı iPhone 15 Pro Max ve iPad Pro 13 inç simülatöründe açar, gerçek metinleri ve kitapları
   okutur, ekranları çeker ve başlıklarla birlikte dizer. Sonuç **app-store-pictures** adlı artifact’tir (90 gün saklanır).
2. Görsellere bak.
3. Aynı görselleri yüklemek için yeniden çalıştır: `upload` açık, `app_version` App Store Connect’te **hazırlanan** sürüm (ör. `1.4.1`),
   `recovery_run_id` birinci adımın çalışma numarası. Böylece baktığın görsellerin aynısı yüklenir.

## Ne yüklenir

| Klasör | Boyut | App Store’daki yeri |
| --- | --- | --- |
| `APP_IPHONE_67` | 1290 × 2796 | iPhone 6,9 / 6,7 inç |
| `APP_IPHONE_61` | 1206 × 2622 | iPhone 6,3 / 6,1 inç |
| `APP_IPAD_PRO_3GEN_129` | 2064 × 2752 | iPad 13 inç |

Hepsi opak RGB PNG’dir. Boyut ya da biçim tutmazsa ilk istekten önce durur.

Başlıklar ve sıra: `scripts/store/pictures.json`. Yerleşim: `scripts/store/compose.py`. Ekranlar: `UITests/StoreScreenshotTests.swift`.
Ekran görüntüleri rötuşlanmaz; yalnızca çerçeve ve başlık eklenir. Başlık yazı tipi Source Serif 4’tür (SIL OFL 1.1, `scripts/store/fonts`);
uygulamaya girmez.

## Neye dokunur, neye dokunmaz

- Yalnızca seçilen sürümün **Türkçe (tr)** sayfasındaki bu üç görsel kümesini değiştirir. Sürüm düzenlenebilir olmalıdır (Prepare for
  Submission, Developer Rejected, Rejected, Metadata Rejected). Yayındaki sürüme, başka dile, metinlere, derlemeye dokunmaz; sürüm
  oluşturmaz, **incelemeye göndermez**.
- Yüklemeden önce o anda duran görselleri **previous-app-store-pictures** artifact’ine kaydeder. Kaydedemezse durur.
- Eski görseller, Apple yenilerin tamamını kabul etmeden silinmez. Hata olursa yarım kalan yeniler geri alınır.
- Bir kümede en çok 10 görsel olabilir; eskiler ve yeniler bir süre birlikte durduğu için küme başına en çok 5 yeni görsel yüklenir.

Bu sınırların testleri: `tests/test_store_upload.py` (her çalışmanın başında, Apple bilgisi olmadan).

## Secrets

`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY`: TestFlight iş akışının kullandığı ekip anahtarı (App Manager). Yalnızca `upload` adımında
okunur, diske yazılmaz.
