# Seda TTS — bildirim

Seda TTS v0.1, Furkan Atasoglu, Apache License 2.0 (`seda-tts-LICENSE`). Kaynak: Hugging Face `atasoglu/seda-tts-v0.1`, revizyon
2c83ccb242af28cf35c4c908e6d92faedcbdb908. Model kartı değiştirilmeden `seda-tts-model-card.md` dosyasındadır.

**Ses, yapay zekâ üretimidir.** Gerçek bir kişinin sesi değildir; eğitim sesi başka modellerle üretildi.

## Atıflar

- Normal konuşmanın eğitim sesi **Ahenk TTS** ile üretildi (Özgür Güler, https://huggingface.co/ozgurguler/ahenk-tts-tr), **CC BY 4.0**.
- Fısıltı ve duygular VoxCPM2 ile üretildi (OpenBMB, Apache-2.0).
- Metin kodlayıcısı `ytu-ce-cosmos/turkish-small-bert-uncased` (MIT) modelinden gelir.
- Metin ön ucu normalizer-tr 0.8.0 (Erdem Tuna, Apache-2.0); adımlar sedalib 1.5.0'dan (Apache-2.0) Swift'e taşındı.

## Değişiklikler (Apache-2.0 §4b)

Model dosyaları (`bert.onnx`, `encoder.onnx`, `decoder.onnx`, `tokenizer.json`, `config.json`) Hugging Face'ten **değiştirilmeden** indirilir. sedalib'in
adımları Swift'e taşındı; gürültü başka bir tohumlu üreteçten gelir.
