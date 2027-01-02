# Dependency and license audit

Audit date: 2026-11-09. Scope: the actual bundled EMA CPU/WASM engine. Root Apache-2.0 applies to new iOS code; third-party terms remain intact. Model, runtime and normalizer are shipped **inside the IPA**, with no CDN or first-run download.

| Included component | Revision / version | License and compatibility |
| --- | --- | --- |
| New Swift/bridge/worker code and SpeechCore | This repository | Apache-2.0 |
| EMA ONNX text/sound/decoder, meta.json | ozcancelik/ema-lightning-web a9a688b19badc36486cdc2444ba957bc63ac860e | Apache-2.0; unmodified converted model graphs; original model by Canberk Aslan |
| tts.js, normalizer.js | Same web revision | Apache-2.0; tts.js prominently marks the change to bundled CPU-only assets; normalizer.js unchanged |
| EMA original model card | Hugging Face e7c96f2fc0ba843cd0f86e02786655bb56f50df8 | Declares Apache-2.0; card preserved in app. ONNX provenance is the web export revision above |
| normalizer.wasm | Same web revision; built upstream from normalizer-tr d0bc1bc6523faa4f6257642190bb723b7f4274a5 | Apache-2.0 plus permissive Rust/Unicode dependencies; upstream NOTICE and dependency license texts retained |
| ONNX Runtime Web | npm 1.30.0; source f2c39fe2f838cf35ce7da92824f5a5e3ee6e88a7 | MIT plus third-party notices; complete MIT text and upstream ThirdPartyNotices.txt included |
| Apple WebKit, Network, AVFoundation, SwiftUI and Foundation | iOS SDK | Apple platform terms; linked system frameworks are not relicensed as Apache |

The runtime package's SHA-512 npm integrity, source revisions and SHA-256/size of **every** bundled asset are recorded in `App/Resources/EMA/ASSETS.json`. `scripts/check-repository.py` validates this inventory; `scripts/verify-ipa.py` verifies the same bytes in the packaged IPA. The runtime's plain CPU build includes only `ort.wasm.min.mjs`, `ort-wasm-simd-threaded.mjs` and `ort-wasm-simd-threaded.wasm` (configured with one thread). No WebGPU, JSEP, CDN, font or web UI assets are included.

## Optional, user-downloaded voices (not in the IPA)

| Component | Revision | License |
| --- | --- | --- |
| Enpeai/enpe-ai-tts, folder `onnx_turbo_6adim` (encoder, decoder_step, vocos_spec, config) | Hugging Face `45d601afa3b88f06445a4f0d43e14d9b0d096eae`; sha256 pinned in `App/Infrastructure/VoicePack.swift` | Apache-2.0 (unmodified weights); Vocoder Vocos MIT; text lists normalizer-tr Apache-2.0; data attributions CC BY 4.0 per model card |
| Enpeai/enpe-ai-tts, folder `onnx_studio` | same revision; `vocos_spec.onnx` is the same file | as above |
| northeasterlyone/neo-axion-nano (`model.safetensors`, LICENSE, ATIF.md, NOTICE) | `5142c41785d5c8ab9d05356098ebbf81c75b2ec0` | weights Neo Axion OpenRAIL-M 1.0 (visible attribution, use restrictions of Annex A passed on); code MIT |
| `alt/neo/front.onnx`, `back.onnx`, `config.json` (bundled, 109 KB) | written by `scripts/research/five-voices/build_neo_graphs.py` from that revision; hold the structure, not the weights | as above |
| atasoglu/seda-tts-v0.1 | `2c83ccb242af28cf35c4c908e6d92faedcbdb908` | Apache-2.0; credit Ahenk TTS (Özgür Güler, CC BY 4.0); BERT MIT |
| ozgurguler/ahenk-cep-tr, folder `onnx` (fp32) | `f8782a9b237fee68587ce91ba802dfbb2f1513bb` | CC BY 4.0; credit Alania (PatientDesk AI, CC BY 4.0); trnorm Apache-2.0, ported |
| ahakan/okur-tts, folder `onnx` | `0c1ae1a9c5e7bcaa46bdff732bc7182c9ae7bd70` | weights CC BY 4.0; `frontend-rs` Apache-2.0, compiled into `Native/EMANormalizerFFI/src/okur` |
| `alt/enpe-engine.js` | Adapted from the reference browser demo (HF Space Enpeai/enpe-ai-tts-demo, Apache-2.0) | Apache-2.0; changes documented in the file header |

The weights are downloaded by the user at runtime from huggingface.co (no user text is sent), verified, and stored in Application Support. Licence texts, model card and the AI-generated-speech notice ship in `App/Resources/EMA/licenses/enpe-ai-tts-*` and are shown in Settings. Antalia-2 Mini (Apache-2.0, 31.3 MB, `alt/antalia-*.js`, pinned Space revision b85000d2…, mirrored byte-identically on Cloudflare R2) is an optional download of the same kind. Yazgı-TTS-1 (Erkam Kavak, Apache-2.0; training-data credits CC BY 4.0 / CC BY 3.0 in its model card) is an optional download of a converted INT8 ONNX pack (`scripts/research/yazgi/build_all.sh`, source revision 87c89ad8…) served from models.ekatech.net; it runs on the native ONNX Runtime 1.30.0 (now linked into the app as well as the extension). Its text front end uses a second normalizer-tr revision, **0.7.0** (tag v0.7.0, commit 9a85c31be4baaa38fdc011f91eb01e2f10828896, Apache-2.0), only through `ema_normalize_yazgi`.

## Preserved terms

- `App/Resources/EMA/licenses/` ships original EMA/web/normalizer license and notice texts, the model card and ONNX Runtime MIT/third-party texts.
- `normalizer-dependencies/` retains the upstream normalizer's full published dependency-license archive, including Rust standard-library notices. Some entries concern optional Python/build dependencies, which are not runtime components of this WASM; preserving the archive does not imply those packages are linked. The core dependencies and Unicode terms are enumerated in `normalizer-tr-THIRD_PARTY_NOTICES.md`.
- Core normalizer dependencies offer Apache-2.0 or MIT choices; tinyvec additionally offers Zlib, and Unicode data has Unicode-3.0 terms. These permissive terms can coexist with Apache-2.0 while retaining notices. Optional LGPL alternatives are not selected; those optional alternatives are not used. MP3 export now separately adds the LGPL-3.0 component documented below.
- Root NOTICE identifies actual included works and modifications. Both root LICENSE/NOTICE and full EMA license assets are copied into the app and release license archive.

Source evidence: [web export](https://github.com/ozcancelik/ema-lightning-web/tree/a9a688b19badc36486cdc2444ba957bc63ac860e), [normalizer](https://github.com/erdemtuna/normalizer-tr/tree/d0bc1bc6523faa4f6257642190bb723b7f4274a5), [runtime](https://github.com/microsoft/onnxruntime/tree/v1.30.0), [model card](https://huggingface.co/canberkkkkkk/ema-lightning/tree/e7c96f2fc0ba843cd0f86e02786655bb56f50df8).

## Build/test tooling

GitHub checkout/upload/download Actions are MIT-licensed tooling pinned to immutable commits. Xcode and GitHub runner/CLI tooling remain under their respective terms. The local Python Playwright test uses installed Playwright (Apache-2.0) and Chromium (BSD and third-party terms); neither is redistributed in the app. The iOS integration test runs Apple's simulator/WebKit and the same bundled engine used by the app.

For any dependency update: review source and binary terms separately, retain complete relevant license/copyright/NOTICE text, mark source modifications, update provenance/hashes and rerun engine + IPA checks. This is a scoped review of the checked-in distribution, not a blanket approval of future dependencies or a claim that a converted model exactly matches the latest upstream model.

## MP3 export (Studio 0.3.0)

lamejs 1.2.1 by Alex Zhukov / LAME contributors is distributed unchanged under
LGPL-3.0 (npm package.json declaration). Its self-contained, readable
`lame.all.js` is loaded as a separate resource by Apple JavaScriptCore. The
full official npm source tarball (including original older LAME notices and
build scripts), upstream README/LICENSE and complete GPL-3.0/LGPL-3.0 texts
ship in `App/Resources/MP3/`. The library is not statically linked; there is no
remote dependency or native binary. The npm build wrapper's use-strict package
is not a runtime dependency of this standalone script.

Apache-2.0 application code can use this separate LGPL-3.0 library while its
own license stays Apache-2.0. The component remains LGPL, with full corresponding
source and notices provided directly in the IPA, a source-sharing control in
Settings, and replacement/rebuild instructions in MP3/REPLACEMENT.md. The
project imposes no reverse-engineering restriction for library modifications.
Do not apply the root Apache license to lamejs. ASSETS.json records the official
npm SHA-512 integrity and every redistributed file's SHA-256. No encoder
modifications were made. Future store/distribution terms must preserve these
rights; an unsigned source-build distribution is prepared here.

H.264/AAC export, drawing and decoding use Apple's AVFoundation/CoreGraphics/
UIKit SDKs; MP3 uses the system JavaScriptCore framework. No FFmpeg, remote
encoder or additional native codec binary is included. The logo is the exact
maintainer-supplied JPEG; Actions creates the iOS icon from that original.

## Native engine and speech provider (1.3.0)

| Component | Version / revision | Provenance and integrity | License |
| --- | --- | --- | --- |
| ONNX Runtime iOS xcframework and Linux test library | 1.30.0 | `Microsoft.ML.OnnxRuntime` NuGet package from api.nuget.org, SHA-256 `30df119bd9164eaa187666d93147448fdd4a9a1a3caf83f1505daf7af2d1c5d2`, verified by `scripts/fetch-onnxruntime.sh` and `scripts/fetch-onnxruntime-linux.sh`. Same version as the bundled onnxruntime-web. CPU EP only. The device slice references `Network.framework` symbols, so the extension links it; no network API is called. | MIT; headers and LICENSE vendored in `Sources/CEMACore/third_party/onnxruntime` |
| Rust toolchain | 1.99.0 (`rust-toolchain.toml`) | Builds `CEMANormalizer.xcframework` with `scripts/build-normalizer-xcframework.sh` (`--locked`, remapped paths, `SOURCE_DATE_EPOCH`) | MIT/Apache-2.0 |
| normalizer-tr 0.8.0 | crates.io, pinned in `Cargo.toml` and `Cargo.lock`, only through `ema_normalize_seda` | The newest release that builds together with 0.4.0 and 0.7.0, which pin the same dependencies exactly | Apache-2.0 |
| normalizer-tr | d0bc1bc6523faa4f6257642190bb723b7f4274a5 | Pinned in `Cargo.toml` and `Cargo.lock`; identical to `normalizer.wasm`; 449/449 corpus parity | Apache-2.0 plus the Rust dependency licenses already shipped under `App/Resources/EMA/licenses/normalizer-dependencies` |

Build flags: `IPHONEOS_DEPLOYMENT_TARGET=17.0`, release profile, static library per slice.


## Audiobook workflow (unreleased)

No third-party code or model was added. New code uses Apple system frameworks only: PDFKit (PDF text layer), Compression (EPUB/ZIP deflate), AVFoundation (`AVAssetExportSession` for M4A), UniformTypeIdentifiers/SwiftUI (`fileImporter`). Parsing of EPUB/ZIP/XHTML is first-party Swift in `Packages/SpeechCore` (Apache-2.0). Encrypted ZIP entries and password-protected PDFs are refused, never bypassed.
