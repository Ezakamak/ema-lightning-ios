# Optional voices: Enpe AI TTS (Turbo6 and Studio)

These files describe the **optional, user-downloaded** alternative voices. They are not part of the bundled EMA engine.

- Model: Enpeai/enpe-ai-tts, Hugging Face revision 45d601afa3b88f06445a4f0d43e14d9b0d096eae, folder `onnx_turbo_6adim`
  (encoder.onnx, decoder_step.onnx, vocos_spec.onnx, config.json). Licence: Apache-2.0 (`enpe-ai-tts-LICENSE`).
  The model card (`enpe-ai-tts-model-card.md`) is kept unchanged.
- Vocoder: charactr/vocos-mel-24khz, MIT licence (https://github.com/gemelo-ai/vocos).
- Text normalisation lists: normalizer-tr by Erdem Tuna, Apache-2.0.
- Training data named by the model card: cloud0day3/antalia-voice-corpus (CC BY 4.0) and the `cc-by` subset of
  alperiox/alania-tr-250h-24k (CC BY 4.0 derivative).
- `alt/enpe-engine.js` is adapted from the reference browser demo (Hugging Face Space Enpeai/enpe-ai-tts-demo,
  Apache-2.0). Changes: no CDN/cache/download code, injected ONNX Runtime, seeded noise, user pronunciation respelling
  applied before normalisation, 24 kHz to 48 kHz conversion, WAV encoder.
- **Studio** ('Yüksek kalite') is folder `onnx_studio` of the same revision. Its `vocos_spec.onnx` is the same file as in Turbo6.
- The model weights are **not modified** by this app; they are downloaded unchanged and verified against a pinned SHA-256.

AI disclosure (from the model card): audio produced by this model is AI-generated synthetic speech. Impersonation, fraud,
deception or unauthorised voice misuse is prohibited. The app shows this notice before the download and in the voice settings.
