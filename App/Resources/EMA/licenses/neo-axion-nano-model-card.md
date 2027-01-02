---
license: openrail
language:
- tr
library_name: pytorch
pipeline_tag: text-to-speech
tags:
- text-to-speech
- tts
- turkish
- tiny
- on-device
- cpu
- neo-axion
- northeasterly-one
---

# Neo Axion Nano

**Türkçe metinden konuşma — yalnızca 5.0M parametre.** Neo ailesinin (Northeasterly One) en küçük ses modeli:
telefonda, eski bir bilgisayarda ya da tek CPU çekirdeğinde çalışacak kadar hafif, 24 kHz, üç konuşma stili
(normal · neşeli · enerjik).

- Tüm ağırlıklar **sıfırdan** eğitildi; içinde başka bir modelin ağırlığı yok.
- CPU'da hızlı: 2 iş parçacığıyla yaklaşık **44x gerçek zaman** (fp32).
- Sayı, saat, tarih, para birimi ve kısaltmalar Türkçe okunur (NeoNorm + NeoG2P, kural tabanlı).
- Lisans: **Neo Axion OpenRAIL-M 1.0** — ticari kullanım serbest, atıf zorunlu, kötüye kullanım yasak.

> **Erken sürüm.** İç kalite kapımızdan şu ölçü(ler) geçmedi: melodi aralığı (gerçek kaydın %85'i). Ses anlaşılır ve temiz, ancak melodisi büyük modelimize göre daha düzdür. Sonraki Nano sürümünde iyileştirilecek.

## 🐍 pip ile kurulum

Neo Axion Nano artık **PyPI**'da. Model ağırlıkları bu Hugging Face deposundan kendiliğinden indirilir.

```bash
pip install neo-axion          # yalnız Neo Axion
pip install northeasterlyone   # tüm Neo ailesi (her ailenin en yeni modeli)
```

Komut satırından:

```bash
neo-axion konus "Merhaba, ben Neo." -m nano -o neo.wav
```

Python'dan:

```python
import neo_axion
neo_axion.konus("Merhaba, ben Neo.", "neo.wav", model="nano")

tts = neo_axion.yukle("nano")      # modeli indirir ve açar
ses, sr = tts("Bugün hava çok güzel.")
```

`model="son"` her zaman Hugging Face'teki en yeni modeli seçer. Tüm aile: `northeasterlyone ekosistem`. Paket kodu MIT lisanslıdır; model bu sayfadaki lisansla gelir.

*English:* `pip install neo-axion` (or `pip install northeasterlyone` for the whole Neo family), then `neo-axion konus "Merhaba, ben Neo." -m nano -o neo.wav`.

## Kullanım

```bash
pip install torch numpy safetensors huggingface_hub pyloudnorm
```

```python
from huggingface_hub import snapshot_download
import sys; yol = snapshot_download("northeasterlyone/neo-axion-nano"); sys.path.insert(0, yol)
from neo_axion_nano import NeoAxionNano

tts = NeoAxionNano(yol)                          # CPU · int8=True ile daha küçük bellek
ses, sr = tts("Merhaba, ben Neo Axion Nano. Saat 14:30'da görüşürüz!", stil="neşeli")
tts.kaydet("Bugün hava çok güzel, biraz yürüyüşe çıkalım mı?", "neo.wav")
```

Komut satırından: `python neo_axion_nano.py "Merhaba dünya" -o neo.wav -s enerjik`

- `stil`: `normal`, `neşeli`, `enerjik` · `tohum`: aynı tohum aynı sesi verir.
- Boş satır paragraf arası duraklamadır.
- Ara ses etiketleri: `[gülme]`, `[gülerek]`, `[hmm]`, `[iç çekme]`, `[kahkaha]`, `[kıkırdama]`, `[soru-hı]`, `[şaşırma-a]`, `[şaşırma-o]`, `[şaşırma-vay]`. Bunlar **ses sahibinin gerçek kayıtlarından** çalınan kısa kliplerdir; model bunları üretmez.

## Örnekler

**Merhaba, ben Neo Axion Nano. Northeasterly One'ın en küçük ses modeliyim.**

<audio controls preload="none" src="https://huggingface.co/northeasterlyone/neo-axion-nano/resolve/main/ornekler/ornek_1_normal.wav"></audio>

**Toplantı 14:30'da başlıyor; lütfen 5 dakika önce hazır olun.**

<audio controls preload="none" src="https://huggingface.co/northeasterlyone/neo-axion-nano/resolve/main/ornekler/ornek_2_normal.wav"></audio>

**Bugün hava çok güzel! Biraz yürüyüşe çıkalım mı?**

<audio controls preload="none" src="https://huggingface.co/northeasterlyone/neo-axion-nano/resolve/main/ornekler/ornek_3_neseli.wav"></audio>

**Sınavı kazandım, inanamıyorum! [gülme] Çok mutluyum.**

<audio controls preload="none" src="https://huggingface.co/northeasterlyone/neo-axion-nano/resolve/main/ornekler/ornek_4_enerjik.wav"></audio>

## Ölçümler

Eğitimde ve seçimde kullanılmayan **48 teyit cümlesi**, ürün yolu (ön uç + model), aynı cümleler.
Otomatik ölçülerdir; kulak testi yerine geçmez.

| | UTMOS ↑ | UTMOSv2 ↑ | CER % ↓ | WER % ↓ | tonlama (yt) | hız | pürüz |
|---|---|---|---|---|---|---|---|
| Gerçek kayıt (aynı cümleler) | 3.67 | 2.77 | 0.73 | 8.3 | 6.8 | 7.6 | 0.136 |
| Neo Axion 15 (~0.2B) | 3.79 | 2.75 | 0.89 | 8.3 | 7.6 | 7.5 | 0.135 |
| **Neo Axion Nano** | 3.69 | 2.74 | 0.62 | 8.1 | 5.2 | 7.7 | 0.138 |

UTMOS / UTMOSv2: otomatik doğallık tahmini (yüksek iyi) · CER / WER: Whisper large-v3 ile harf / kelime hatası (düşük iyi) ·
tonlama: perde aralığı, yarım ton (gerçek kayda yakın iyi) · hız: hece/sn · pürüz: 4–12 kHz spektral düzlük (gerçek kayda yakın iyi).

## Mimari (kısaca)

Kendi tasarımımız: ConvNeXt tabanlı fonem kodlayıcı + kısa dikkat katmanları → fonem düzeyinde **akış eşlemeli**
prozodi (süre, perde, enerji örneklenir) → ConvNeXt mel kod çözücü → Vocos tipi iSTFT vokoder. Okunuş kural tabanlı
(NeoNorm + NeoG2P), sinir ağı kullanmaz.

## Bilinen sınırlar

- Tek ses, yalnız Türkçe.
- Melodi (tonlama) büyük modelimiz Neo Axion 15'e göre daha düz; uzun metinlerde ses biraz tekdüze gelebilir.
- Ara sesler model içinde değil, hazır kayıt klipleridir.
- Özel isimler ve yabancı kelimelerde okuma hataları olabilir.
- int8 sürüm daha az bellek kullanır ama ses kalitesi biraz düşer; fp32 önerilir.

## Sorumlu kullanım

Üretilen sesler yapay zekâ üretimidir. Gerçek bir kişiyi taklit etmek, dolandırıcılık, yanıltma ve yapay zekâ
beyanını gizleyerek yayın **yasaktır** (LICENSE, Ek A).

## Lisans ve atıf

- Model ağırlıkları: **Neo Axion OpenRAIL-M Lisansı 1.0** (`LICENSE`) — ticari kullanım serbest, atıf zorunlu: *"Neo Axion Nano — Northeasterly One"*.
- Kod (`*.py`): MIT (`LICENSE-CODE`).
- Eğitim metinleri: ISSAI Turkish Speech Corpus (CC BY 4.0), Ulaş Polat ve Kaan Aydınlı'nın filtrelenmiş sürümleri (MIT); ayrıntı `ATIF.md`.

```bibtex
@misc{neoaxionnano2026,
  title  = {Neo Axion Nano: a tiny Turkish text-to-speech model},
  author = {{Northeasterly One}},
  year   = {2026},
  url    = {https://huggingface.co/northeasterlyone/neo-axion-nano}
}
```

---

## English summary

**Neo Axion Nano** is a tiny Turkish text-to-speech model (5.0M parameters, 24 kHz, three speaking styles) by
Northeasterly One. All weights were trained from scratch (no third-party model weights inside); text normalization and
grapheme-to-phoneme conversion are rule-based. It runs about 44x faster than real time on 2 CPU threads.
Weights: Neo Axion OpenRAIL-M 1.0 (commercial use allowed, attribution required, misuse such as voice impersonation
or fraud prohibited); code: MIT. Generated speech is AI-generated and must not be presented as a real human recording.

<sub>Neo Axion Nano 1 (56,000. adım · vokoder aşama1)</sub>
