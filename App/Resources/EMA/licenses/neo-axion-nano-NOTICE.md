# Neo Axion Nano — bildirim

**Neo Axion Nano — Northeasterly One**

Ses, yapay zekâ üretimidir. Model ve ürettiği sesler yayımlanırken ya da bir üründe kullanılırken yukarıdaki atıf görünür bir yerde
verilir (lisans, madde 2). Bu uygulama atfı indirmeden önce, ses sayfasında ve bu sesle okunmuş bir kaydı paylaşırken gösterir.

Ağırlıklar **Neo Axion OpenRAIL-M Lisansı 1.0** ile lisanslıdır (`neo-axion-nano-LICENSE`, değiştirilmedi). Lisansın Ek A'sındaki kullanım
kısıtları uygulamayı kullanan herkes için aynen geçerlidir. Özetle: gerçek bir kişiyi taklit etmek, dolandırmak, sahte kanıt üretmek, sesi
gerçek bir insan kaydı gibi sunmak, taciz, nefret söylemi, çocuklara zarar, kişileri rızası olmadan hedef almak ve bu kısıtları
hafifleten bir türev yayımlamak yasaktır. Bağlayıcı olan lisans metnidir.

Kaynak kodu (`.py` dosyaları) ayrıca MIT lisansıyla sunulur: Copyright (c) 2026 Northeasterly One

## Nasıl kullanılıyor

Kaynak: Hugging Face `northeasterlyone/neo-axion-nano`, revizyon 5142c41785d5c8ab9d05356098ebbf81c75b2ec0. `model.safetensors`, LICENSE, ATIF.md ve
NOTICE dosyaları yayıncının deposundan **değiştirilmeden** indirilir.

- Model yalnızca PyTorch için yayımlandı. Ağın yapısını anlatan iki küçük ONNX dosyası (`front.onnx`, `back.onnx`) uygulamayla gelir ve ağırlıkları
  indirilen `model.safetensors` içinden okur (`scripts/research/five-voices/build_neo_graphs.py`). Hassasiyet düşürülmedi.
- Okunuş kuralları (NeoNorm v2, NeoG2P v6, `nano_onuc.py`) Swift'e taşındı. Köşeli parantez içindeki metin ses etiketi sayılmaz, okunur;
  özgün kodun hata verdiği sayılar (örneğin `192.168.1.1`) okunur.
- Ses sahibinin kayıtlarından kesilmiş ara sesler (gülme, iç çekme …) uygulamada çalınmaz.
- Ses yüksekliği bütün kayda göre değil, cümle cümle sabit bir katsayıyla ayarlanır.

## Yayıncının atıf dosyası (ATIF.md, değiştirilmeden)

# Atıflar — Neo Axion Nano

Kullanırken atıf: **"Neo Axion Nano — Northeasterly One"**

## Model
Neo Axion Nano'nun tüm ağırlıkları Northeasterly One tarafından **sıfırdan** eğitildi; içinde başka bir modelin
ağırlığı yoktur. Okunuş (NeoNorm + NeoG2P) kural tabanlı kendi kodumuzdur.

## Eğitim verisi
- **Ses:** tek bir ses sahibinin, rızasıyla kendi sesinden üretilmiş Türkçe konuşma verisi ve gerçek kayıtları.
  Sentetik kısım **VoxCPM2** (OpenBMB, Apache-2.0) ile ses sahibinin referans kayıtlarından üretildi; VoxCPM2
  yalnız veri üretiminde kullanıldı, modelin içine girmez.
- **Metin (yalnız metin kullanıldı, ses kullanılmadı):**
  - ISSAI Turkish Speech Corpus (TSC) — Mussakhojayeva vd. 2023, ISSAI, **CC BY 4.0**, DOI 10.48342/0xes-sf45.
  - Ulaş Polat — `ulaspolat/tsc-tr-filtered-94h` (TSC'nin filtrelenmiş sürümü), **MIT**.
  - Kaan Aydınlı — `KaanAydinli/tsc-tr-filtered-94h-clean` (metin onarımı), **MIT**.
  - Northeasterly One'ın kendi okuma ve sayı cümleleri.
- **Ara sesler** (`[gülme]`, `[nefes]` …): ses sahibinin gerçek kayıtlarından kesilmiş kısa klipler; pakette
  ayrı dosya olarak bulunur, model bunları üretmez.

## Ölçüm araçları (yalnız ölçüm; modele girmez)
Whisper large-v3 (OpenAI, MIT / Apache-2.0) · UTMOS22 (MIT) · UTMOSv2 (MIT).

## Şeffaflık
Bu modelin ürettiği sesler **yapay zekâ üretimidir**.
