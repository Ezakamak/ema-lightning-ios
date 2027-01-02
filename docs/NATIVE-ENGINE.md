# Native EMA engine (1.3.0)

The system voice cannot run inside WebKit, so 1.3.0 adds a second, fully native implementation of the EMA pipeline. The WASM/WebKit **Studio engine is unchanged and remains the default** inside the app; the native engine serves the system speech provider and is validated against the Studio engine.

## Components
| Layer | Location | Notes |
|---|---|---|
| Normalizer | `Native/EMANormalizerFFI` | Same `normalizer-tr` revision `d0bc1bc6523faa4f6257642190bb723b7f4274a5` as `normalizer.wasm`, `AmbiguityPolicy::Fallback`, C ABI, panic-safe, 32 KiB in / 512 KiB out limits. Built as `CEMANormalizer.xcframework` (Rust 1.99.0). |
| ONNX Runtime | `Packages/EMANativeCore/Sources/CEMACore` | ORT 1.30.0 C API, **CPU execution provider only** (no CoreML/NNAPI), FP32 graphs `text.onnx`, `sound.onnx`, `decoder.onnx`. Cancellation via `RunOptionsSetTerminate`. |
| Text pipeline | `EMATextPipeline` | Swift port of `text-preparation.js`, `tts.js` frontend/alphabet/chunk/gaussian/word/plan/window logic, pronunciation matcher, uppercase reading, dictionary snapshot. |
| Service | `EMANativeCore` | `NativeSpeechService` keeps only the newest request; `SpeechRun` speaks it: SSML, symbol readings, sections, resampler, markers. |
| Engine store | `SpeechEngineStore` | One set of networks per process, shared by all audio units of the extension. Refuses a voice that is missing, damaged, locked or too large, and lets EMA speak. |
| Crash guard, report | `VoiceCrashGuard`, `SpeechReport` | A marker file before each dangerous step of a downloaded voice; a text-free report for the app's diagnostics page. |
| Mapped weights | `ema_model.c` | Gives ONNX Runtime an outline of the model whose large weights point into the model file, so they are mapped, not copied. Speech extension only, downloaded voices only; falls back to a normal load. |
| Stream | `ema_stream.c` | One ring buffer per audio unit (12 s, 48 kHz mono Float32), atomics SPSC, lock-free/allocation-free render path, generation ids so stale audio can never reach a newer request. The producer waits for a render call that is still copying, never the other way round. |

## Parity
* Normalizer: 449/449 corpus items identical WASM vs native (`tests/test-normalizer-parity.mjs`).
* Inference: `tests/fixtures/ema-reference.json` is recorded from the shipped JS + onnxruntime-web pipeline; Swift tests compare plan, noise, latent heads and audio against it.
* Deterministic seeds are shared with the Studio engine.
* Optional voices (Enpe, Antalia-2 Mini): `Voices/` and the text front ends in `EMATextPipeline`, compared with the shipped JavaScript by `AlternativeVoiceParityTests` (`scripts/voicepack/make-parity-reference.mjs` records the reference). Status and limits: `VOICEOVER-ALT-VOICES.tr.md`.
* Neo, Seda, Ahenk, Okur: text and audio compared with the publishers' Python and Rust by `FiveVoicesFrontEndTests` and `FiveVoicesTests` (fixtures: `scripts/research/five-voices/make_golden.py`, `make_audio_golden.py`). `NEW-VOICES-2027-01.tr.md`.

## Known differences and limits
* Pitch is not supported by the model; the provider ignores it (documented, not faked).
* Volume is PCM gain, rate drives the frame planner.
* Word markers are proportional estimates, not model alignment.
* The extension carries its own copy of the three models (~35 MB duplicated in the IPA); it never reads the app bundle.
* The extension cuts long sentences into shorter chunks than the app (`ChunkLimits`), so its audio of a long sentence is not identical to the Studio engine's.
* Extension memory limits are not publicly documented; measured numbers are in `NATIVE-ENGINE-BENCHMARKS.md`.
* Marker API byte-offset semantics are compiler-verified only, not device-verified.
