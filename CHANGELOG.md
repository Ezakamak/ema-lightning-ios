# Changelog

## Unreleased — five more voices (branch claude/magical-feynman-4rramd)

### Added
* Optional voices **Neo Axion Nano, Seda, Ahenk Cep and Okur**, and **Enpe AI in high quality (Studio)**. All of them run on the native engine only, offline, also in Lockdown Mode. Files are the publishers' own, from Hugging Face first and from models.ekatech.net when that fails. Measurements and limits: `docs/NEW-VOICES-2027-01.tr.md`.
* Ways of reading, only those the models were trained for: eight emotions and a whisper for Seda, three styles for Neo, seven emotions for Ahenk. A book or recording keeps the way it was begun in.
* Enpe has one list of nine voices and the choice "Hızlı" or "Yüksek kalite". The vocoder both need is loaded and stored once; each quality is deleted by itself.
* A download can be paused, also over a restart of the app, and goes on where it was.
* Neo, Seda, Ahenk and Okur are offered to VoiceOver by the same experimental switch, which stays off by default. Identifiers of the older voices are unchanged.
* The attribution Neo's licence asks for is shown before the download, with the voice, and when something read by it is shared.

### Not verified (device)
* Nothing of this has run on an iPhone, and nobody has listened to it.

## 1.5.1 (40.1)

* **VoiceOver, reported by a blind listener:** swiping begins with the bar at the top, so the way back comes first on every page; then the page, and the strip of controls last. Until now the strip came first, and the app opened with "Ses, EMA". A new page begins at its way back.
* On the page of the voices VoiceOver no longer stops at the button "Ses, seçili". It stays on the screen, and Voice Control and Switch Control still have it.
* Yazgı is named as a voice for the app only, before its download and under "VoiceOver’da kullan".
* A copy that is signed again (SideStore) looks for the shared folder under the name of its new team. The extension keeps its name "EMA Lightning Konuşma", as the owner decided for the store; only the ad hoc IPA 37.3 was called "EMA Lightning Ses".

## 1.5.0 (39.1); the same code as 1.4.1 (37.1) on TestFlight

* **Downloaded voices in VoiceOver all sounded like EMA on an iPhone** (first report from a phone), and Tanılama showed no measurement. Likely cause, not yet confirmed on a phone: iOS lets the speech extension read the shared folder but not write there, and without a place for its crash guard the extension refused every downloaded voice. It now keeps its records in the first place that takes them: the shared folder, its own folder, the keychain of the App Group. With none of them a voice is loaded only when half as much memory again is free.
* Tanılama asks the extension itself for the last measurement, says where its records are, and looks at the list of iOS again two seconds after iOS was asked to renew it.

## 1.4.1 (36.1)

### New design
* **One page, one control strip.** The app opens on a page that is written in and listened to; there is no separate editor and player. The sentence being read stays dark, the others step back, and a line in the margin marks it. The strip at the bottom is the same on every page: voice, main button, speed, and one line that says what is going on and how much is left. The main button is one button for everything it does, and whatever sounds can be stopped from every page. The three tabs are gone; History and Settings are in the library behind the page (users who knew the tabs are told once).
* **Player:** previous/next sentence, touch a sentence to jump, "Buradan oku" in the selection menu, position slider, 0.75× to 3×, sleep timer, lock screen and headset controls, Magic Tap. Every recording and book goes on where it was left; what was not heard to its end is on the page when the app opens. A long jump can be taken back. Reading goes on with the screen locked.
* **Library:** books and recordings in one list with search, progress by chapter, share, rename, edit and delete from the "…" of a row. Deleting asks first; clearing or replacing the page can be undone; a draft survives when the app is closed. Texts that no recording holds are kept under "Taslaklar" when another text takes the page. Several recordings can be deleted at once.
* **Correcting a text** keeps the place: the caret stands at the sentence that was being heard, and reading goes on there or at the first change.
* **Books:** PDF, EPUB and TXT open from the page, the library or the Files app. Listening starts after the first part; the rest is made on the way or as a whole for sharing. A file without chapters of up to 20,000 characters is opened as a text. A book that is in the library already is recognised and offers to go on. Progress is measured in time.
* **Voices:** one page. A touch plays a sample and chooses the voice, also before anything is downloaded (samples are bundled). Another voice goes on with the open text at the same sentence. Size, progress, cancel, retry and delete are in the same place; a download goes on where it broke off, by itself when the app was suspended, and every page says when a voice is ready.
* **Settings** by category, new: text size, reading at once after pasting, storage. Diagnostics and Developer Mode moved to a page of their own.
* The shared video has the look of the page and names the voice as artificial; words are no longer cut at the end of a line. Videos are limited to three minutes and say so.
* Failures are one sentence with a way out ("Yeniden dene", "EMA ile oku", "Ses seç", "Depolama"). A text or a book that breaks off in the middle goes on with the part that failed. Technical detail stays in Developer Mode and in the report.
* New colour roles with light, dark and Increase Contrast values; Liquid Glass for the floating controls on iOS 26, system material before.

### Reading without WebAssembly (Lockdown Mode)
* EMA, Enpe AI and Antalia-2 Mini also run natively in the app (ONNX Runtime, the engine of the system voice). It reads when the web view has no WebAssembly, when the web engine fails, when its answer is late after a cold start, and when the app leaves the screen. Single texts, long texts, streaming and books are covered. Nobody is asked to switch Lockdown Mode off. Where WebAssembly works, the web engine stays the default.
* A failure moves the same request to the next engine before anything was heard. The web engine stays loaded for two minutes after a text, so the next one starts at once.
* The personal dictionary now applies in the same way to Enpe and Antalia in the app: longest match first, Turkish endings, dotted İ. The app's own names (EMA, VoiceOver, Antalia-2 Mini, MB, GB) are read as they are said.

### The voices of VoiceOver (speech extension)
* **The newest request wins.** Swiping quickly through items speaks the last one; a cancelled request leaves no sound and no marker behind.
* All audio units of the extension share one set of networks. The weights of Enpe AI and Antalia-2 Mini stay in their files: peak memory on Linux 168 → 91 MB and 105 → 74 MB. Long first sentences are cut, so the first sound comes sooner (Enpe 2.6 → 1.1 s on Linux); short items of Enpe start about 0.1 s later than before.
* EMA steps in when a downloaded voice is missing, damaged, closed before the first unlock, too large for the memory that is left, or was in use when iOS ended the extension; then that voice pauses for a while. Tanılama says in plain words why.
* Words that VoiceOver spells ("k" + "âr") are read as a whole again. The dictionary file is readable on a locked phone from the start.
* The switch stays experimental: nothing of this has been measured on an iPhone.

### Fixed in the last round
* The main button said "Duraklat" while the sound was paused.
* A corrected text could go on in the middle of the changed word; it goes on at the beginning of that sentence.
* No half lines under the bar when the keyboard comes or goes, at the end of a text, or on a turned phone; there the line in the margin stood beside the wrong sentence.
* Sheets on iPad had two background colours. At the largest letters "Metne dön" ran out of its button.
* A download that loses its connection, or meets a server that does not answer for a moment, tries again by itself after 3, 10 and 30 seconds and goes on where it was.
* A request keeps the dictionary it was begun with, also when a new one arrives while the engine gets ready. The library names the new chapter as soon as it is read.

### Tests and tools
* `ProviderAudioUnitTests` run the audio unit of the extension in the simulator: same sound for any block size, markers in order, quick swiping, two units at once, a deleted voice.
* The UI flows and the Dynamic Type layout tests had never run in CI; they do now, on iPhone 15 Pro Max and iPhone SE. `scripts/check-test-results.py` fails when a test class runs in no workflow or a skip has no reviewed reason.
* `scripts/verify-signed-ipa.py` checks the signed app before it is uploaded. `apple-api-check.yml` names marketing versions.

## Unreleased — voluntary tips (StoreKit 2)

### Changed
* Settings: the last row **EMA Lightning’i Destekle** replaces the external Kreosus link. It opens a native sheet with the three
  corporate-site support cards (same titles, texts and Eka artwork, 64 pt thumbnails from the asset catalog) and their
  App Store prices (`Product.displayPrice`). Consumable tips `com.ekatech.emalightning.tip.small|medium|large`; Apple's own
  purchase sheet; success, pending (Ask to Buy), cancelled, failed and offline handled; every transaction verified and
  finished, also from `Transaction.updates`; one purchase at a time; repeatable. Nothing is unlocked, nothing is shown
  unasked, products are requested only while the sheet is open. Local `StoreKit/EMALightning.storekit` for the scheme and
  `TipJarStoreKitTests`.
## Unreleased — downloaded voices in VoiceOver (experimental)

### Added
* **Enpe AI and Antalia-2 Mini as system voices**, off by default: Settings ▸ Alternatif sesler ▸ "İndirilen sesleri VoiceOver'da göster". Both run natively in the speech extension, offline. If a pack is deleted, damaged or does not fit in memory, EMA Lightning reads the text instead.
* "Son okuma ölçümü" names the voice that spoke and why a downloaded voice was replaced.

### Changed
* Downloaded packs move once from the app's private folder to the App Group folder the extension can read; nothing is downloaded again.

### Fixed
* **Enpe AI read numbers and abbreviations wrongly**: "1.250,75 TL" became "bir. iki yüz elli…", "Dr." and "3. kat" ended the sentence, "5kg" lost its number, "0532" its zero, and numbers of 13 or more digits were dropped. Numbers, amounts, dates, times, ordinals and abbreviations are now written out before sentences are split, in the app and in the speech extension.
* Enpe AI also reads these correctly now: "Sok.", initials ("H. pylori", "M. Kemal"), Roman numerals ("II. Selim"), "2x1", units (mg, ml, GB, km/sa, m², °C), "Rh+", "3 + 4 = 7", and e-mail and web addresses, whose dots no longer end a sentence.
* The speech extension no longer ends a section of a long text after "Dr.", "3.", "vb." or an initial.

### Not verified (device)
* Memory, time to first sound and speed of these voices inside the extension, and listening with VoiceOver. No iPhone has run them yet.

## Unreleased — audiobook workflow (branch claude/adoring-franklin-fidz3s)

### Changed (2026-12-22)
* **Pronunciation rules apply to words with Turkish endings and no apostrophe** (`maillerime`, `podcastleri`, `PDFler`) in the EMA Studio engine and the system voice. Shared cases: `tests/fixtures/pronunciation-suffix-cases.json`. Optional Enpe/Antalia voices are unchanged.
* Corrected readings: `PostgreSQL` → `post gres kyu el`, `RAM` → `ram`. Published to the central dictionary as version 2 on 2026-12-22. Not listened to.

### Added (2026-12-19 session)
* **Dynamic Type on all Studio screens**: adaptive stacks instead of text caps (no `dynamicTypeSize` limits, no `minimumScaleFactor`); the tab bar is a real sibling under the content so "Oku" can no longer hide behind it; voice title and "Çevrimdışı" badge stack at accessibility sizes; the audiobook action bar is a bottom `safeAreaInset`. New `DynamicTypeLayoutUITests`.
* **Antalia-2 Mini optional voice pack** (see TASKS.md), consent screen, delete, offline.
* **Enpe Core ML production path**: compute-unit policy (thermal/low-power lowering), model-cache key + integrity manifest, ONNX fallback, constant-memory streaming playback with pause/resume/skip, on-device compute-plan report. Parity test enveloped against ONNX.
* **Audiobook robustness**: import limits and typed errors, resume without the pause→resume race, intact-WAV check, `progress.log`, hardened ZIP/EPUB/PDF handling, MP3/M4A export fixes.
* Yazgı-TTS-1 research report + reproducible conversion scripts.
* Yazgı-TTS-1 optional voices (8 voices, 97.2 MB, native ONNX Runtime, pinned SHA-256 pack on models.ekatech.net); normalizer FFI gains the 0.7.0 "preserve" entry for Yazgı only; golden tests against the Python front end and ONNX reference.

### Not verified (device)
* Dynamic Type/VoiceOver on a physical device, Core ML speed/Neural Engine placement, listening quality of Antalia, battery/heat. Simulator CI is not a device.

### Added
* **Enpe: streamed playback + native Core ML path.** Owner measured ≈2 min before the first sound for 2,713 characters (iPhone 15 Pro). Long texts now start playing after the first short part (`StreamingPlayback`, first part ≤160 characters of whole sentences, remaining parts queued as they finish; the joined recording is only saved). On iOS 18+ the Enpe networks can run through Core ML instead of WebView/WASM (`EnpeCoreMLEngine`; Settings ▸ Alternatif sesler ▸ Hızlandırma: Otomatik / CPU / CPU+GPU / CPU+Neural Engine / ONNX, plus an on-device "Hız ölçümü yap" comparison). Owner device numbers (iPhone 15 Pro, 392 characters = 29 s of speech): Core ML 0.7 s (40× real time, automatic ≈ Neural Engine), CPU only 1.0 s, GPU 1.4 s. Conversion tooling in `scripts/coreml/` (dequantised INT8 weights, padding masks, float16 multi-function packages ≈84 MB). The Core ML packages are **not** in store builds and not hosted anywhere yet: only preview TestFlight builds (`ios-testflight.yml`, `bundle_coreml=true`) carry them; older iOS and builds without packages keep the ONNX path. Not verified: Neural Engine placement on device, ONNX↔Core ML quality by structured listening, battery/heat.
* **Audiobook: direct play button.** The finished screen offered only share/export items. It now leads with **Dinle** (adds the single-file book to Geçmiş once, then plays; button toggles Duraklat / Devam ettir; position readout; VoiceOver label/hint; id `audiobookPlay`). The library entry is created once, so repeated taps never duplicate it.
* **Optional alternative voices (Enpe AI TTS Turbo6, Apache-2.0)**: Settings ▸ Alternatif sesler downloads a pinned, SHA-256-verified 84 MB pack from Hugging Face after an explicit consent (licence + AI-generated-speech notice), offers 4 female and 5 male voices, and deletes it again. Runs offline on the existing WKWebView/onnxruntime-web path (`alt/enpe-engine.js`, `alt/enpe-worker.js`, output converted 24 → 48 kHz); an audiobook keeps the voice stored in its manifest (`AudiobookManifest.voice`, optional, old manifests unaffected). EMA Lightning stays the default and bundled engine; the system-voice extension is untouched. Not listened to; device RAM/battery pending.
* **Create box without a visible character limit**: text beyond the engine's safe 1,000-character request limit is split automatically (`SpeechPlan`), rendered in the background with "Parça n / m" progress, joined into one recording and played. Audiobook mode remains for import and chapter management.
* **Single M4A with chapter markers** written as a real QuickTime text chapter track (`MP4ChapterTrack`, streaming, byte-compared with ffmpeg fixtures); AVFoundation reads the chapters back in the simulator test.
* Supertonic-3 offline measurements (size/RAM/speed) in `docs/MODEL-EVALUATION.tr.md`; nothing added to the app.
* **Uzun metin / sesli kitap** (Create ▸ ⋯ menu): import TXT (UTF-8/16, Windows-1254), EPUB (spine order, chapter titles) and text-layer PDF from the Files app, review/edit extracted chapters, synthesize in ≤600-character parts split at paragraph/sentence boundaries. Parts are written to disk with a manifest, so a paused, interrupted or low-disk job resumes where it stopped. Scanned PDFs are refused (no OCR); password/DRM-protected files are never opened.
* Streaming `WAVStitcher` joins parts in 64 KiB blocks (edge-silence trim, 0.15 s / 0.55 s pauses); one WAV for the whole book or one numbered WAV per chapter via the share sheet.
* WAV and M4A (AAC) export next to the existing MP3 and MP4 exports.
* `scripts/pronunciation-review-gate.py`: candidates can only enter a release batch with a named human listening review.
* Docs: `docs/TASKS.md` (inventory), `docs/MODEL-EVALUATION.tr.md`, `docs/STUDY-VOICEOVER-CHECKLIST.md`, `docs/HANDOFF.md`.

### Not verified
* No physical-device run (VoiceOver, background/termination, memory, listening quality of seams). No OCR. No new voices/models were added.

## 1.3.0

### Added
* Native offline EMA engine (ONNX Runtime 1.30.0 C API, CPU execution provider only; Rust `normalizer-tr` port with a C ABI at the same revision as the WASM normalizer).
* Apple Speech Synthesis Provider extension: voice "EMA Lightning – Türkçe" (`tr-TR`, `net.ekatech.ema-lightning-ios.voice.tr-TR.ema`), offline, usable when the app is not running.
* Streaming PCM ring buffer with generation-based cancellation, render-thread safe; SSML subset, symbol/punctuation readings, markers, long-text sectioning.
* App Group pronunciation dictionary snapshot (atomic, checksum-validated, bundled fallback).
* Settings > "Sistem Sesi ve Erişilebilirlik": availability status from public APIs, VoiceOver / Spoken Content guides, listening test.
* Uppercase word reading (ANKARA is read as a word; TBMM, ABD stay spelled) in both engines.
* `native-speech-provider.yml` CI: repository checks, native Linux tests with real models, iOS build with embedded extension, unsigned IPA verification.

### Changed
* Version 1.3.0 for the app and extension. WASM Studio engine stays the default in the app.
* The extension copies the three models into its own bundle (about 35 MB duplicated in the IPA).

### Not verified
* Physical-device, VoiceOver and Spoken Content behavior, extension memory limits and on-device latency (see `docs/SYSTEM-SPEECH-DEVICE-TESTING.tr.md`).


## Unreleased — reading fixes

- 158 editable pronunciation suggestions and persistent personal overrides in Settings.
- Prose/list/Markdown punctuation preparation before the unchanged Turkish normalizer.
- Original editor, history and MP4 text retained; no second voice or model download.
- Removed the extra bottom recording-count bar; live WebKit host moved into Create tab icon.
- New opening example text shared with the example action.
- Broad tests are opt-in via workflow_dispatch; this follow-up is code-only, without CI/build.

## 0.3.0 — Studio preview

- New Create, History and Settings UI, light/dark appearance, supplied logo/icon.
- Persistent local WAV/text archive, search, replay/seek, rename and deletion.
- Offline real MP3 encoding and portrait H.264/AAC MP4 with estimated phrase captions.
- System share sheet, cancellation, export validation and partial-file cleanup.
- Developer-only diagnostics by default; original real EMA engine retained.
- Complete LGPL MP3 component source, notices and replacement instructions bundled.
- Tests and icon/IPA/portable ZIP generation run in GitHub Actions.

All notable changes will be recorded here. Versions follow MAJOR.MINOR.PATCH. Entries in Unreleased are not published releases.

## Unreleased

- Real EMA Lightning ONNX model is now the default engine; Apple system voice remains an explicit alternative.
- Bundled FP32 text/sound/decoder graphs, Turkish normalizer WASM and ONNX Runtime Web 1.30.0; no CDN or first-use download.
- Worker-based cancellable CPU inference, 48 kHz native WAV playback, 1,000-character input cap and model-error reporting without silent fallback.
- Hosted iOS Simulator inference tests, offline browser tests, asset provenance hashes and IPA payload verification.
- Physical iPhone airplane-mode and listening/performance validation remain pending.

### Initial foundation

- Independent Apache-2.0 iOS foundation with SwiftUI, injectable speech engine and tested text validation.
- Apple Turkish system voice preview; native EMA/ONNX inference remains pending.
- Unsigned IPA CI for PRs/main/tags and draft GitHub Releases for successful version tags.
- Turkish/English installation, contribution guidance, architecture, dependency audit and Issue templates.
- Explicit credits to Canberk Aslan and Özcan Çelik; preserved upstream license/notice snapshots.

### Device diagnostics (0.2.0, unreleased)

- Synchronous Read receipt and independent Form button actions.
- Persistent visible WebKit host, window attachment validation, separate page/bridge handshakes.
- Twenty real-event stages, elapsed times, copy/share diagnostics and input/key/identifier redaction.
- Explicit Swift continuation cancellation, per-stage timeouts, detailed Worker/JS/ORT/WebKit/HTTP errors and actual AVAudioPlayer completion.
- Added state-machine, failure/recovery and UI regression tests. Physical iPhone/iOS 27 validation remains pending.
