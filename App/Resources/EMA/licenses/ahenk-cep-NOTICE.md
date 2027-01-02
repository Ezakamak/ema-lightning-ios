# Ahenk Cep — bildirim

**Ahenk Cep, Ahenk (https://github.com/ozguradmin/ahenk-turkish-tts), CC BY 4.0**

Özgür Güler'in Ahenk Cep modelinin ağırlıkları Creative Commons Attribution 4.0 International ile lisanslıdır (`ahenk-cep-LICENSE`).
Kaynak: Hugging Face `ozgurguler/ahenk-cep-tr`, revizyon f8782a9b237fee68587ce91ba802dfbb2f1513bb, `onnx/` klasörünün fp32 dosyaları. Dosyalar
**değiştirilmeden** indirilir. Model kartı değiştirilmeden `ahenk-cep-model-card.md` dosyasındadır.

**Ses, yapay zekâ ile tasarlandı** (kartta "f022"); gerçek bir kişinin sesi değildir.

## Atıflar

- Alania Turkish Synthetic Speech by PatientDesk AI (https://huggingface.co/datasets/cloud0day3/alania-synthetic-speech-tr), CC BY 4.0.
- Mimari ve ses çözücü: EMA Lightning (canberkkkkkk/ema-lightning, Canberk Aslan), Apache-2.0.
- Metin ön ucu trnorm ve örnekleme döngüsü (ahenk-turkish-tts a27c48e, Apache-2.0, Copyright 2026 Özgür Güler) Swift'e taşındı
  (`AhenkNormalizer.swift`, `AhenkLexicon.swift`, `AhenkEngine.swift`).

Kartta eğitilmediği söylenen "laughter" stili uygulamada sunulmaz.
