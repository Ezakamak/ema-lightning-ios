# Yazgı-TTS-1 — bildirim

yazgı-tts-1
Copyright 2026 Erkam Kavak

This model and its code are licensed under the Apache License, Version 2.0 (see LICENSE).

The model was trained with the following data and tools, credited under their licenses:

- Alania Synthetic Speech TR (cloud0day3/alania-synthetic-speech-tr), CC BY 4.0
- YODAS2 (espnet/yodas2), subset tr000, CC BY 3.0; each video by its uploader, listed in ATTRIBUTION.md
- Common Voice 21.0 (Mozilla Foundation), CC0 1.0
- MediaSpeech (OpenSLR 108, Kolobov et al.), CC BY 4.0
- FLEURS (Google), CC BY 4.0
- normalizer-tr, Apache-2.0 (text front end)
- SpeechBrain spkrec-resnet-voxceleb, Apache-2.0 (speaker embeddings)

## Değişiklik bildirimi (Apache-2.0 §4b)

EMA Lightning, Yazgı-TTS-1'in özgün PyTorch ağırlıklarını (erkamk/yazgi-tts-1, revizyon
87c89ad84556fb3f1c171f7f88a37ddc0f806b04; model.pt SHA-256 ba8acbd3…, codec.pt SHA-256 34bb58a6…)
değiştirilmiş biçimde dağıtır:

- Ağırlıklar dört ONNX grafiğine dönüştürüldü (prefix_embed, talker, tail, codec_decoder); örnekleme
  ve dikkat maskeleri dışa aktarıma uygun biçimde yeniden yazıldı, matematik aynı kaldı.
- Grafikler ONNX Runtime ile dinamik INT8 olarak nicemlendi.
- Sekiz hazır sesin jetonları önceden hesaplanıp voices.f32 dosyasına yazıldı; ses klonlama
  kodlayıcısı pakete alınmadı.
- Metin ön ucu (frontend.py, text.py, turkish_text.py) Swift'e taşındı; normalizer-tr 0.7.0
  "preserve" ilkesiyle kullanılır.

Dönüşüm hattı: scripts/research/yazgi/build_all.sh (EMA Lightning deposu). Değiştirilmiş paket
models.ekatech.net/yazgi-tts-1/ adresinden SHA-256 ile sabitlenmiş olarak indirilir.
