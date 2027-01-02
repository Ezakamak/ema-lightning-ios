# Handoff — 2027-01-02: five more optional voices (branch claude/magical-feynman-4rramd)

**Not merged, no PR, nothing sent to the App Store or TestFlight.** Nothing has run on an iPhone and nobody has listened to the voices. Measurements, variants, decisions, licences and the open device checks: [NEW-VOICES-2027-01.tr.md](NEW-VOICES-2027-01.tr.md).

* **What:** Neo Axion Nano, Seda, Ahenk Cep, Okur (one voice each) and Enpe Studio (the nine Enpe voices in high quality). Native engine only (`SpeechVoiceFamily.isNativeOnly`), so they work in Lockdown Mode and never open the web view.
* **Files:** the publishers' own, unchanged. Hugging Face first, then the byte-identical copy on R2 (`models.ekatech.net/<pack>/<revision>/`), on the owner's word. `scripts/voicepack/voices-pack.json` pins them, `fetch_voices.py` loads them for tests, `mirror_to_r2.py` copies and reads back (needs a Cloudflare token with R2 write).
* **Neo** is published for PyTorch only. `App/Resources/EMA/alt/neo/*.onnx` hold the structure and point into the downloaded `model.safetensors`. A new revision of the model needs `build_neo_graphs.py` again.
* **Code:** engines `EMANativeCore/Voices/{Neo,Seda,Ahenk,Okur}Engine.swift` with `VoiceSteps.swift`; front ends `EMATextPipeline/{Neo,Seda,Ahenk,Okur}Frontend.swift`, `AhenkNormalizer.swift`, generated `*Lexicon.swift`; Okur's Rust front end and normalizer-tr 0.8.0 (Seda) in `Native/EMANormalizerFFI`. Studio is `EnpeEngine` with other files.
* **The way a voice reads is part of its name** (`VoiceManner.swift`): `seda@whisper/sad`, `kadin_1@studio`. Books and recordings store that name. Names without "@" mean what they always meant.
* **Downloads:** `VoicePackStore.pause()`; a paused download survives a restart. A file another complete pack has too is hard-linked, not loaded (Enpe's vocoder).
* **VoiceOver:** the four single voices are in the extension behind the existing switch (off by default). Studio and Yazgı are not. Old identifiers are unchanged.
* **Found by the simulator run 53291765602:** the system voice catalog refused file names with capitals, so Neo's `LICENSE` would have removed *every* downloaded voice from VoiceOver. Fixed, with a test on Linux too.
* **Commits** are by Emir Aksu as `AGENTS.md` demands; GitHub shows them as unverified because this environment has no key for that identity.

# Handoff — 2026-12-31: 1.5.1 (40.1) waits for review, 1.5.0 (39.1) is on sale, the owner pauses for school

* **1.5.0 (39.1)** is `main` (`66a4808`, PR #23) built again under a new number, because 1.4.1 (36.1) was approved and is on sale: downloaded voices in VoiceOver sounded like EMA (`RecordStore`, see `SYSTEM-SPEECH.en.md`). The owner reported on 2026-12-29 that it is fixed on the phone; no report of Tanılama yet, so the cause and the free memory are not measured. Submitted on the owner's word: submission `5976e291-2edd-4941-a63e-95b74159f199`, approved and on sale since (checked 2026-12-31), new "What's New" text (run 52469512864). Every signed build leaves a development certificate "Created via API" at Apple; after about ten the archive step fails with "maximum number of certificates" and the owner revokes only those.
* `SharedGroup` lets a copy that is signed again with SideStore find its App Group; the extension keeps the name "EMA Lightning Konuşma" (the owner's choice for the store).
* **1.5.1 (40.1)** was built from the branch `claude/awesome-clarke-6dhkv9` (`d9cc043`, run 53023090131), **not merged to `main` yet**: three VoiceOver fixes for the mail of a blind listener (way back first, strip last, no "Ses, seçili" on the page of the voices) and the note that Yazgı reads in the app only. Submission `81ca312e-9278-408e-b5c6-773d22df181e`, WAITING_FOR_REVIEW, release manual (run 53024847972). Tests: 53014492884, everything but the new order test, whose own mistake was corrected and which passed on both iPhones in 53021200335; it measures the order of the app's elements (before the fix the strip came first, run 53010928991). VoiceOver itself has not been heard with it. **Next:** listen with VoiceOver on an iPhone before the release; pull request to `main` on the owner's word.
* **Release number: 1.4.1 (36.1)** (owner decision, not 1.5.0). Merged by PR #22 (`66e88c4`), all three runs of the PR green (52188437013, 52188437014, 52188436998). TestFlight run 52194447328, delivery 470b24d1-e438-43df-a3bf-27916cfc0395, state VALID. Whether a tester group has the build was not checked. **Submitted for review on the owner's word** (run 52337768518, submission 13c0820e-a279-4bce-aa23-51bc5bc41b0e, WAITING_FOR_REVIEW) with **manual release**: after the approval nobody gets it until the owner presses the button in App Store Connect.
* **Owner's report from a real iPhone (36.1, 2026-12-28):** the interface works, old recordings are kept, "Oku" starts without a hang, sound goes on with the screen locked and after a phone call. Not reported yet: quick VoiceOver navigation with EMA, the place after closing and reopening. No numbers were measured. The three tips are APPROVED; the release is manual and the owner's decision. What else comes back from the phone decides the thresholds of the extension (`TASKS.md`).
* **In the app:** one page for writing, listening and books, one control strip, one library; the native engine (EMANativeCore) in the app for Lockdown Mode, a missing WebAssembly and the background, WebAssembly stays the default where it works; drafts, corrections that keep the place, resumed downloads. The points of the design review and their state: `docs/research/design-review-2026-12-27.md`.
* **Speech extension:** one shared engine store, newest request wins, crash guard, memory thresholds, mapped model weights, a report in Tanılama that says why EMA spoke instead of the chosen voice. Details and the open device checks: `VOICEOVER-ALT-VOICES.tr.md`, `SYSTEM-SPEECH-DEVICE-TESTING`.
* **Measured on Linux** (not a phone), before → after: Enpe 168 → 91 MB, long sentence to first sound 2568 → 1098 ms, short item 286 → 383 ms (**slower**, the price of the memory); Antalia 105 → 74 MB, 1895 → 735 ms, 219 → 235 ms.
* **Measured on the simulator** (not a phone): EMA in the extension first sound 57–293 ms, about 72 MB; the app with Lockdown Mode on speaks natively, first sound 1.55 s, real-time factor 0.64; web engine 3.97 s cold, 0.32 s warm.
* **Simulator limits:** the iOS 26 simulator does not list extension voices, so three provider tests skip there. iOS 17 and iOS 27 have not been looked at.
* **Audit findings** of Apple's Dynamic Type check are measured: every text the audit names is looked up at the default and at the largest size and must grow by 1.4×; one that does not, or that is not found, is a failure.
* **For a phone only:** everything in the "BEKLEYEN" lists of the two documents above: VoiceOver with a downloaded voice, memory and speed, locked screen, Lockdown Mode, sound from the lock screen.
* **App Store pictures** of the final design are in the draft of 1.4.1 (run 52226718438, 5 each for iPhone 6.7", iPhone 6.1" and iPad 13"; the owner agreed). The pictures before them: artifact `previous-app-store-pictures` of that run. 1.4.0 is unchanged.
* **Decided by the owner:** the "Album Gallery" card of the support page and the sentence about the right to read a text in the import sheet stay.
* **Known and small:** at the largest letters, with the keyboard open and the caret at the end, the feet of the line before are seen below the bar.

# Handoff — 2026-12-27, branch integration (branch claude/elegant-clarke-b8agwh)

* Merged on top of main (tip jar, pronunciation rules): `claude/vibrant-maxwell-47uxso` (Yazgı) and `claude/funny-pascal-iaer39` (native Enpe/Antalia for the speech extension, WebAssembly preflight). **Not merged to main, no PR.**
* Fixed while merging: `YazgiEngine.swift` and `TipJarStore.swift` used the same Xcode object IDs (Yazgı now has `…F0001/F0002`); Yazgı would have been published to the system voice catalog as an Enpe pack (`VoicePack.systemEntry` is now nil for it). The experimental switch sits on the redesigned Alternative voices overview.
* **Not compiled for iOS yet**: no Actions run exists for this merge.
* Open, in order:
  1. Lockdown Mode: the app only refuses clearly when WebAssembly is missing. Use the native EMA engine in the app instead (the Yazgı merge already links `EMANativeCore` into the app target), and native Enpe/Antalia; cover single speech, long text, streaming and audiobook. Keep WASM as the default when it exists.
  2. Review P0–P7 in `VOICEOVER-ALT-VOICES.tr.md`: list updates after download/delete, memory, first audio, cancel, long text, locked device. Keep the experimental switch until P8 (device).
  3. Run Actions. Red before this merge: the Apple Dynamic Type audits (iPhone + iPad). Jobs 157562685863 and 157564265440 of run 51033325270 failed on the voices branch; their logs were not read.
  4. Merge to main by PR, then `ios-testflight.yml` with a version above 1.4.1 and a build above 35.1, `bundle_coreml=false`. No App Store submission.

# Handoff — 2026-12-19, Yazgı-TTS-1 integration (branch claude/vibrant-maxwell-47uxso)

* **Yazgı-TTS-1 is an optional download** (Settings ▸ Alternatif sesler): 8 voices (`yazgi-female-01…04`, `yazgi-male-01…04`), 97.2 MB, consent + licence + delete like the other packs. Runs **only** on the native ONNX Runtime path (EMANativeCore), never in WebKit (WASM needs ≈600 MB). No WebKit fallback: a Yazgı failure is reported, not silently replaced by another voice.
* Pieces: `ema_normalize_yazgi` in `Native/EMANormalizerFFI` (normalizer-tr **0.7.0**, tag v0.7.0 = commit 9a85c31b, "preserve" policy; EMA keeps d0bc1bc/"fallback", byte-identical to normalizer.wasm) · `CEMACore/yazgi_ort.c` (4 graphs, KV cache kept as ORT values) · `YazgiFrontend.swift` (port of frontend.py/text.py/turkish_text.py) · `YazgiSynthesizer.swift` (loop, Gumbel sampling, windowed codec decode 16/4) · app `YazgiEngine.swift` (serial queue, cancel, 24→48 kHz, memory-warning release) · `EMASpeechEngine` single + session paths.
* Pack: rebuilt with `scripts/research/yazgi/build_all.sh` (bit-identical SHA-256 to the research report), hosted at `models.ekatech.net/yazgi-tts-1/87c89ad8…/int8/` (R2 `ekatech-voice-models`, with LICENSE/NOTICE/ATTRIBUTION). No Hugging Face source exists for the converted pack (the owner publishes PyTorch only), so this pack has no HF primary. `scripts/voicepack/yazgi-pack.json` + `check_pack_catalog.py` pin it.
* Verified on Linux (not a phone): front end vs Python **466/466** identical (parity corpus + eval texts), greedy generation **frame-identical** to Python/ORT, sampled output repeatable with a seed, cancel, damaged pack rejected; all 40 EMANativeCore tests pass.
* CI run 50534699117 @ ecdc524 (simulator on an Apple-silicon runner, **not a device**): `OptionalVoiceEndToEndTests.testYazgiVoicesDownloadRenderBookAndDelete` **passed** — 97.2 MB download + SHA-256 in 2.4 s, `yazgi-female-01` 9.12 s of audio in 7.22 s (RTF 0.76), `yazgi-male-01` 7.04 s in 4.86 s (RTF 0.67), seeded repeat identical, Stop mid-render cancels cleanly, audiobook keeps the voice, EMA still renders, delete removes the files. So the iOS ONNX Runtime build does run the INT8 graphs (MatMulInteger). Integration tests 55 run, 0 failures (3 skipped by design); Linux 41 tests incl. Yazgı green; build, IPA, validation green. Red: only the same 3 Dynamic Type audit tests as before (iPhone + iPad), unrelated to Yazgı.
* **Owner test on iPhone (TestFlight 1.4.0 (31.1)): "gayet iyi çalışıyor"** — the owner's own listening/use report; no RTF/RAM numbers were taken on the device.
* Settings ▸ Alternatif sesler redesigned (c337d95): one compact "Ses motoru" list (EMA + one row per pack with state/size/voice in use), each pack on its own page; Core ML settings only on the Enpe page. TestFlight 1.4.0 (32.1) uploaded, Delivery cf4a9f41-0d69-464e-bd82-a7e6b7da0eb8 (31.1: d47f36d9-9bd6-4451-a574-8a8276ebf38c). A signing failure before it was the Apple account's development-certificate limit (CI automatic signing creates one per run); the owner revoked old ones.
* **Device-only, still not measured:** RTF, peak RAM (Linux process ≈330 MB), heat, 3 GB devices, listening quality (INT8 codec), MatMulInteger speed on iPhone ARM. The app links ONNX Runtime statically now (before: only the extension): unsigned IPA 84.0 → 94.2 MB (run 50534699117). A shared dynamic ORT framework for app + extension would win this back; not done.

# Handoff — 2026-12-19, third session (branch claude/vibrant-maxwell-47uxso)

* Dynamic Type, Antalia pack, Core ML production, audiobook robustness: see CHANGELOG "2026-12-19 session". SpeechCore: 137 tests, 0 failures (Linux).
* Antalia files live in R2 bucket `ekatech-voice-models` (custom domain `models.ekatech.net`, path `antalia-mini/<40-char revision>/…`, SHA-256 identical to the pinned HF Space revision). The app tries Hugging Face first (owner decision) and falls back to models.ekatech.net (`VoicePack.fallbackFolders`) on unreachable host / bad status / size or hash mismatch. `pub-…r2.dev` is enabled on the bucket but unused; disable it if not needed. Not tested from inside Turkey.
* Yazgı: integrated later the same day (section above). Supertonic: untouched by owner instruction.
* Final CI run 50527723202 (simulator, not a device): every job green except the 3 audit tests below on iPhone and iPad (job progress screen, XXXL audiobook screens, History/Settings/Pronunciation). Integration tests: 54 run, 0 failures (3 skipped by design). TestFlight 1.4.0 (29.1) uploaded with bundle_coreml=true (preview), Delivery UUID 3394c9a7-befe-4f40-be67-476125bc282d; not submitted to the App Store.
* Apple `.dynamicType` audit — measured with the DEBUG audit probe (`AuditProbeUITests`, workflow input `audit_probe=true`, minimal screens, repeated):
  - Plain List, ScrollView, long List, long ScrollView, app list styling, bottom inset bar, NavigationLink row, dialog button, tab bar with labels removed at accessibility sizes, combined Form header: **0 findings**.
  - A row that switches HStack/VStack with **if/else** at accessibility sizes: its texts flagged "partially unsupported" every run; the same row with **AnyLayout**: 0. → `AdaptiveStack`, `AdaptiveLabelStyle`, the job progress row and the Alternative voices rows now use AnyLayout / a custom Layout (same look, stable identity).
  - Toolbar "Kapat" in a sheet: flagged every run even on the minimal screen (system nav bar item, does not scale by design) → ignored in the handler.
  - The real audiobook review screen in isolation (root or sheet, with or without its bottom bar) still flags "Metin", "<n> karakter" and the footer; these three are measured growing by `testAudiobookReviewTextsReallyGrowAtLargestAccessibilityTextSize` and are ignored only on that basis. Root cause inside that screen not isolated.
  - Not yet explained: the element-less "unsupported" finding on History/Settings/Pronunciation and the job screen's "Listeye dön"/"Bölümleri ayrı…" findings. Not ignored.
* `EnpeCoreMLTests` envelope correlation 0.898 vs threshold 0.9 on the runner: threshold NOT loosened.
* Known gaps: `SpeechViewModel.speakLong` leaves its temp job folder if the app is killed mid-run (clean on launch); `renderGate` back-pressure not applied to the standalone audiobook job.
* Device-only, unverified: everything about VoiceOver/Dynamic Type on hardware, Core ML timing/ANE, voice quality.

# Handoff — 2026-12-18, second session (continuation)

Branch: `claude/adoring-franklin-fidz3s` (not merged, **no PR**). Authoritative task list: [TASKS.md](TASKS.md).
Rules that still apply: `AGENTS.md` (never skip/weaken tests; no device claims; signing secrets untouched; bundle id fixed; nothing released).
Nothing on Cloudflare (live, D1, Workers) was touched; no payments/donations/paid voices/new models; `ekatech-study-ios` untouched.

## Was GitHub Actions used? Yes — and why
Owner instruction for this repo: Actions are unlimited, run `native-speech-provider.yml` and `pronunciation.yml` (workflow_dispatch) after changes and read the logs. Simulator tests cannot be run on this Linux container, so Actions was the only way to run them. Every red run was read before the next dispatch. Wasted runs, honestly: one (50298807797) for a UITests compile error I introduced; two iPhone jobs died on runner `simctl` timeouts before any test ran (fixed in `scripts/boot-sync-simulator.py`: retries for `simctl list`, tolerated `simctl boot` timeout).

## What was done this session
1. **Real-file import** (`IntegrationTests/DocumentImportFixtureTests.swift`, fixtures in `IntegrationTests/Fixtures/`): bugs found and fixed (CRLF counted twice; Project Gutenberg licence read aloud). Passing on the iPhone simulator.
2. **Render cost + session** (`RenderCostMeasurementTests`): `EMASpeechEngine.RenderSession` used by `AudiobookJob.run`; identical audio, 1.5–1.9× faster. **Cancel → boot OOM fixed** (the web view is recycled after an aborted operation).
3. **Per-chapter WAV/M4A/MP3** done and verified (simulator). **Single M4A with chapters now works**: `MP4ChapterTrack` (SpeechCore) adds a real QuickTime text chapter track; streaming file-to-file (constant memory); AVFoundation reads `["Bir","İki"]` back in the simulator (run 50350399130). Button restored in `AudiobookView.swift`. Apple Books/real players: DEVICE.
4. **Create box without the visible 1,000 limit** (latest request): `SpeechPlan` (SpeechCore) + `SpeechViewModel.speakLong` — long text is segmented in the background (parts ≤600 chars, the engine's 1,000 limit untouched), rendered through an ephemeral resumable `AudiobookJob`, joined into one history recording and played; Stop cancels without leaving a recording or part files; box ceiling 200,000 characters, beyond which the message points to the audiobook mode (import, chapters, pause/resume, per-chapter export stay there). Tests: `SpeechPlanTests` (Linux), `LongTextQuickModeTests` (simulator, results below).
5. **Pronunciation**: worklist CSV with `listened(yes)` + `--import-csv` human-only gate. **0 approvals, no reviewer records created.**
6. **Accessibility**: audits of audiobook screens, History, Settings and pronunciation dictionary; XXXL tests; iPad job; measured text growth test. Remaining finding: Apple's Dynamic Type audit false-positives on the review/job screens (details in TASKS.md).
7. **Model research** (no third-party code executed): Supertonic-3 measured offline on Linux x86 — 398 MB, ≈607 MB peak RSS, RTF 0.30–0.34 (1 thread) / ≈0.16 (4 threads); not added to the app.

8. **Optional alternative voices (latest request)** — Supertonic-3 integration paused by the owner. Researched Enpe AI TTS, Antalia-2 Mini and Yazgı-TTS-1 (comparison in `MODEL-EVALUATION.tr.md`; card numbers are the models' own claims, nothing was listened to). **Enpe AI Turbo6 integrated as an optional download** (Settings ▸ Alternatif sesler: consent screen with licence/AI notice, pinned SHA-256-verified 84 MB download, 9 voices, delete). EMA stays default and bundled; the speech-provider extension and the bundled EMA files are untouched. Antalia (one voice, below EMA on its own card) and Yazgı (PyTorch-only, ≈613 MB) were **not** integrated, with reasons in the doc.
   - Proof so far, all on the **iPhone simulator, not a device** (run 50396652453 @ f152213): `OptionalVoiceEndToEndTests.testEnpeVoicesDownloadRenderBookAndDelete` **passed** on the real WKWebView path — download of 87.7 MB took 3.1 s on the runner, `kadin_1` rendered 7.47 s of 48 kHz audio (wall 9.4 s incl. boot), `erkek_4` 7.91 s, an audiobook kept its manifest voice, EMA still rendered afterwards, deleting removed the files and a later request failed loudly. All 5 `VoicePackStoreTests` passed (hash mismatch / wrong size / missing file install nothing; truncated file is never served). `ENPE-*` lines in the job log.
   - Measured outside the phone (Linux, same onnxruntime-web 1.30 WASM runtime): Enpe ≈519 MB peak vs EMA ≈314 MB in the same harness. **Device RAM/battery/heat not measured; quality not listened to.**

## Final CI state (simulator = **not a device**)
Latest full run: [Native · 50361313378 @ ce7de48](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50361313378): repository validation, extension declarations, native core on Linux, iOS build + embedded extension, unsigned IPA = **success**. Simulator jobs (iPhone + iPad) = **failure**, tests below. [Pronunciation swift_only · 50356427460 @ 5b8e864](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50356427460) = success (SpeechCore 80 tests on macOS incl. `SpeechPlanTests`; no SpeechCore change after it).

Run history for this stretch: 50350399130 (chapter track proven), 50354529833 (build broke: missing `import SpeechCore` in `SpeechView` — my error, fixed in `5b8e864`), 50356421842 (build green; `LongTextQuickModeTests` were not yet in the workflow's test list → added in `ce7de48`), 50361313378.

iPhone simulator, **passing** (simulator, not a device): `testRealSynthesisJobCompletesResumesAndStitchesChapters` (`M4A-CHAPTERS count=2 ["Bir","İki"] starts 0.00/1.43`), all 5 `DocumentImportFixtureTests`, TXT/PDF import tests, render-cost and session tests, **all 4 `LongTextQuickModeTests`** (long text is split in order within the engine limit; ceiling message points to the audiobook mode without mentioning 1.000; **real EMA: 1,300 characters → one joined recording, duration equals the file, no temporary part files left (38 s)**; Stop leaves no recording and a new request works), `testAudiobookReviewTextsReallyGrowAtLargestAccessibilityTextSize` (iPhone and iPad), `testAudiobookScreenIsReachableLabelledAndAudited`, `testReadButtonReachableAtLargestAccessibilityTextSize`, `testStudioAndSystemVoiceScreensPassAccessibilityAudit`, `testAudiobookScreensAtLargestAccessibilityTextSize` (iPhone), `testHistorySettingsAndPronunciationAtLargestAccessibilityTextSize` (iPad).

**Red, on purpose (tests not weakened):**
- Apple's `.dynamicType` audit: `testAudiobookImportReviewScreenPassesAudit`, `testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone`, `testHistorySettingsAndPronunciationScreensPassAccessibilityAudit` (iPhone and iPad), `testAudiobookScreensAtLargestAccessibilityTextSize` (iPad). It flags plain static texts that the growth test proves do scale (14.3→51.3 pt, 61.7→566.7 pt), different elements per run, once with no element at all; the sheet's "Kapat" system button never scales by design. A warm-up pass was tried and did not help (removed). Needs local Xcode reproduction.
- `testHistorySettingsAndPronunciationAtLargestAccessibilityTextSize` on iPhone: failed once in the dictionary navigation step (passed in the previous run, iPad passes); retry + diagnostics (`DICT-NAV`) added, result pending the next run.


## Still PENDING / BEKLEYEN (needs a physical device or a human)
- Enpe AI voices on a phone (**owner measured on iPhone 15 Pro: 2,713 characters ≈ 2 min until done; with one blocking render nothing was audible meanwhile — addressed by streamed playback, see Streaming section**): Turkish naturalness/pronunciation and whether the female/male labels match (labels are the model card's), WebContent peak memory on older devices (3 GB RAM class), latency, heat, battery, a 1-hour book; privacy-policy wording for the optional download (owner).
- **Owner-verified on a real iPhone (1.4.0, 2026-12-19): EMA as system voice and VoiceOver work.** Still pending: real Dynamic Type/iPad layout, the remaining steps of `SYSTEM-SPEECH-DEVICE-TESTING.tr.md` if the owner wants them recorded individually.
- Listening to stitched audiobook seams; a 1-hour book; memory, latency, battery; pause/resume after a long job on a device; the new long-text box with a real multi-minute text on a phone.
- Real EPUB/PDF from the Files app (fixtures are public-domain files and **generated** PDFs).
- Opening the per-chapter M4A/MP3 files **and the single chaptered M4A** in real players (Apple Books).
- Supertonic-3 on a phone (memory/latency/heat/energy) and listening to its Turkish voices; legal review of its OpenRAIL-M obligations.
- Pronunciation: a human must listen; then import the CSV and follow the runbook. Owner decisions: donations/paid voices, OCR, production Cloudflare release, adding any new model.

## CI note for run 50396652453 (@ f152213)
- Build, unsigned IPA, extension declarations, repository validation: **success** (new files registered by hand in the Xcode project; `check-repository.py` passes).
- `Native core on Linux` **failed on `RealtimePlaybackTests.testRealtimeHostAgainstSlowerProducer`** (gap total 0.12 s, limit 0.1 s at 12 s slot / 4×). Diagnosis: wall-clock timing on a shared runner; this commit touches nothing in `Packages/EMANativeCore` or the extension, and earlier runs show the same kind of gaps at 8× (0.5–2.6 s) that the test tolerates. Not weakened, not re-run; flagged as a flaky timing test.
- iPhone: new `testHistorySettingsAndPronunciationAtLargestAccessibilityTextSize` failure was **caused by this change** (Settings got one more row; the old long `swipeUp()` overshot and the off-screen dictionary row left the accessibility tree) and the growth test lost its chapter probes the same way. Both now use short drags (`nudge`) — result in the next run. Apple `.dynamicType` audit reds are unchanged (see above).

## Latest CI (run 50405071746 @ 44ecf0c; simulator, **not a device**)
- Repository validation, build + embedded extension, unsigned IPA, extension declarations, **Native core on Linux: success** (the earlier `RealtimePlaybackTests` timing failure did not recur).
- iPhone simulator job: **28 passed, 3 failed** — the 3 are only Apple's `.dynamicType` audit tests (`testAudiobookImportReviewScreenPassesAudit`, `testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone`, `testHistorySettingsAndPronunciationScreensPassAccessibilityAudit`). Passing now: growth test, XXXL audiobook, XXXL History/Settings/dictionary, support link, read button, `OptionalVoiceEndToEndTests` (`ENPE-DOWNLOAD seconds=6.7`, kadin_1 7.47 s audio / 8.9 s wall, erkek_4 7.91 s / 8.2 s), all `VoicePackStoreTests`.
- iPad job: 6 passed, 4 failed — the same Apple audit tests plus `testAudiobookScreensAtLargestAccessibilityTextSize` (audit flags a nameless, zero-size element: "unsupported"). Which element Apple flags changes from run to run ("Kapat", "Sorun bildir", "Listeye dön", a zero-frame element), while the measured growth test proves the texts scale. Not weakened; root cause not found; needs Xcode on a Mac.
- Fixed this stretch (real bugs): audiobook keyboard could not be dismissed and hid the import button (now "Bitti" toolbar button + interactive dismiss); read button fixed height (earlier); UI test scrolling overshoot after Settings grew a row.
- TestFlight: run 50401090495 uploaded version 1.4.0 (includes the optional voices; keyboard fix came after it — dispatch again for a build that has it).

## Audiobook play button (owner feedback after TestFlight 1.4.0)
Owner: after 20/40/60/80/100 % only four share-style items appeared, no play button. Fixed in `AudiobookView.swift` (`JobSection`, completed state): primary **Dinle** button, shared `RecordingPlayback` passed from `SpeechView`. UI test `testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone` now taps it and checks Duraklat/Devam ettir. Needs a new TestFlight build to reach the owner; audible playback is a device check.

## Ad hoc IPA (owner request)
`ios-testflight.yml` now has a `delivery` input (`testflight` default | `adhoc`). Ad hoc: same archive, export method `release-testing`, nothing uploaded; the job prints the device count of both profiles (app + speech extension) without identifiers. Run 50457064109 (version 1.4.0, @ branch head at the time): **success, 2 registered devices in each profile**; artifact `signed-testflight-ipa` (≈84 MB, kept 3 days) on the run page. A separate `ios-adhoc.yml` was tried first but GitHub only dispatches workflows that exist on the default branch. Whether the owner's own device is one of the 2 is **unverified** (the UDID was not shared). Installing needs a computer (Finder/Apple Configurator, or a Windows tool such as iMazing/3uTools) or an OTA page, which was not built.

## Enpe speed: streaming playback + Core ML (owner report: 2,713 chars ≈ 2 min before sound)
- Code: `App/Infrastructure/StreamingPlayback.swift`, `EnpeCoreMLEngine.swift`, `EMASpeechEngine` (native path shortcuts), `SpeechViewModel` (acceleration setting, benchmark), `AlternativeVoicesView` (Hızlandırma section), `SpeechCore/Enpe/EnpeDSP.swift`, `scripts/coreml/*`, workflow job `enpe-coreml` in `native-speech-provider.yml`, preview flag `bundle_coreml` in `ios-testflight.yml`.
- Owner device result (iPhone 15 Pro): see MODEL-EVALUATION.tr.md table. Core ML works on device and first audio started immediately; quality "gayet iyi" (informal).
- **CI limits:** the macOS runner VM crashes (segfault) when Core ML loads/runs the models, in every process layout I tried (merged or per-bucket packages, separate processes, separate compute units; loading alone in a child process works). The job still shows green because the script records crashes in `coreml-report.json` — do not read that as a pass. Numerical ONNX↔Core ML parity therefore exists only as `EnpeCoreMLTests` (simulator) results, not as a runner benchmark.
- iPad accessibility job: the `.dynamicType` audit reds (documented, Apple audit nondeterministic) are unchanged; no test was weakened.
- PENDING (device/human): first-run time after a cold app start (11 s compile on Otomatik/Neural Engine; if it repeats every launch, make Yalnız CPU the default), listening comparison ONNX vs Core ML, Neural Engine usage proof (Instruments / MLComputePlan), heat/battery, hosting decision for the 84 MB Core ML packages (owner), privacy-policy wording for the optional HF download (owner).

## Suggested next steps
1. Read the CI results above; any red test is a finding (do not re-run without diagnosing).
2. Dynamic Type audit: reproduce locally in Xcode on the review/job screens; the measured growth test already proves the texts scale.
3. Everything in the device list above.

---

# Earlier handoff (first session of the day) — kept for history

## What was added this session
1. **SpeechCore (pure Swift, tested)** — `Packages/SpeechCore/Sources/SpeechCore/Audiobook/`: `TextSegmenter`, `TextCleaning` (+`TextDecoding`), `ZipArchive`, `MarkupScanner`, `EPUBReader`/`HTMLText`, `WAVStitcher`/`WAVFile`, `AudiobookManifest`. Tests: `Tests/SpeechCoreTests/AudiobookTests.swift`. 37 tests pass locally on Linux (Swift 6.0.3 toolchain from download.swift.org, `swift test` in `Packages/SpeechCore`); the Apple-only deflate test runs in the macOS CI job.
2. **App** — `App/Features/Audiobook/` (`AudiobookJob`, `DocumentImporter`, `AudiobookView`), entry card + ⋯ menu item on the Create tab, `RecordingStore.addFile`, WAV/M4A in `ExportCoordinator`, 4-format adaptive grid in `RecordingDetailView`. Registered manually in `EMALightning.xcodeproj/project.pbxproj` (ids `…0501–0504`; the project lists files explicitly).
3. **Pronunciation** — `scripts/pronunciation-review-gate.py` (+ `tests/test_pronunciation_review_gate.py`): promotion only with a named human *listening* review in `data/pronunciation/reviews.jsonl` (file does not exist yet = 0 approved). Sync cache quota (`trimStaleChunks`, 96 MiB manifest cap).
4. **Docs** — `TASKS.md`, `MODEL-EVALUATION.tr.md`, `STUDY-VOICEOVER-CHECKLIST.md`, `STUDIO.tr.md` audiobook section, `CHANGELOG.md`, feedback doc statuses.
5. UI test `testAudiobookScreenIsReachableLabelledAndAudited` (menu → screen → labelled controls → accessibility audit).

## Verification actually performed
- Local: SpeechCore 37/37 (Linux), `cloudflare/pronunciation-api` `npm test` 13/13, `node tests/test-text-preparation.mjs`, `tests/test-pronunciation-scale.mjs`, `python3 scripts/check-repository.py`, review-gate unit tests 5/5.
- CI (workflow_dispatch on this branch): see the table in the last section; results are copied from the Actions pages, not assumed.
- **Not performed:** anything on a physical iPhone; VoiceOver by a person; listening to stitched audio; real EPUB/PDF files from the Files app; memory/latency/battery numbers; live Cloudflare/D1 (nothing deployed, no Cloudflare resource touched).

(The old "Open work" list was superseded by the section above.)

## CI results (filled at the end of the session)

Code is frozen at commit `f22efe6` for the runs below (later commits are docs, `scripts/pronunciation-review-gate.py` and its Python test only).

| Run (workflow_dispatch, branch head) | Result |
| --- | --- |
| [Native engine and system speech provider · 50284855653 @ f22efe6](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50284855653) | success: repository validation, extension declarations, native core on Linux, iOS simulator build with embedded extension, unsigned IPA verify, simulator tests |
| [Pronunciation dictionary checks (swift_only) · 50284681393 @ a480a26](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50284681393) | success: SpeechCore tests on macOS (includes Apple-only deflate test), sync/offline EMA tests |

Simulator results from run 50284855653 (iOS simulator, **not a device**):
- `AudiobookIntegrationTests` 3/3 passed: TXT Windows-1254 decode + empty/unsupported rejection; PDF with text layer imported and image-only PDF refused (`noText`); **real EMA synthesis job** (2 chapters → 2 parts → completed → numbered per-chapter WAV 48 kHz → new job object sees finished state → missing part detected). The whole real-model test took 9.0 s on the CI runner (includes per-part server/page/worker start) — a CI figure, not an iPhone figure.
- `AccessibilityUITests` 3/3 passed, including the new audiobook screen audit (`.sufficientElementDescription`).
- `SpeechProviderTests` (1) and `SystemSpeechPathTests` (2) were **skipped** by the simulator, as before; Audio Unit discovery/real-time system speech stay unverified until a device run.
Earlier first-commit run 50282510659 also succeeded; its `swift` counterpart 50282514061 succeeded.

Not run by me this session: `ios.yml` (device IPA build is covered by the native workflow's IPA job), `ios-testflight.yml`, `ipad-screenshots.yml`, `apple-api-check.yml`, `privacy-website.yml`. Nothing was released or uploaded.

### Final runs (session end, 14:50 TR)
| Run | Result |
| --- | --- |
| [Native engine and system speech provider · 50287269133 @ 7aed4cf](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50287269133) — contains all app/Swift code of the branch | success (all 6 jobs). `AudiobookIntegrationTests` 3/3 incl. real EMA job and **per-chapter M4A files open with AVAudioPlayer and match the WAV duration (±0.25 s)**; `AccessibilityUITests` 3/3. Real-model job took 15.2 s on the CI runner (varies run to run; 9.0 s earlier) |
| [Pronunciation dictionary checks (swift_only) · 50287356083 @ 2ee48bd](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50287356083) — SpeechCore on macOS incl. fuzz/malformed-input tests | success |
Commits after 7aed4cf/2ee48bd: docs only (runbook, README pointer, handoff). Local: SpeechCore 39/39 on Linux, review-gate tests 6/6.
Per-chapter format choice (WAV/M4A) is in the UI (`confirmationDialog`); only build + automated tests cover it, no human has used it.

### Also prepared
`docs/PRONUNCIATION-RELEASE-RUNBOOK.tr.md` (staging → production → rollback commands; **nothing executed**), `scripts/pronunciation-review-gate.py --worklist`.
