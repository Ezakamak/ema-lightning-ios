# Handoff — 2026-12-18 (written for 14:58 TR time stop)

Branch: `claude/adoring-franklin-fidz3s` (not merged, no PR opened). Authoritative task list: [TASKS.md](TASKS.md).
Rules that still apply: `AGENTS.md` (Actions are unrestricted for this public repo; never skip/weaken tests; no device claims; signing secrets untouched; bundle id fixed).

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

## Open work, in suggested order
1. Read the last CI results; fix anything red (dispatch again after fixes: `gh api -X POST repos/Ezakamak/ema-lightning-ios/actions/workflows/native-speech-provider.yml/dispatches -f ref=claude/adoring-franklin-fidz3s`; `pronunciation.yml` with `-F inputs[swift_only]=true`).
2. Real-file import tests: add small public-domain TXT/EPUB/PDF fixtures and run `DocumentImporter` in a simulator integration test (PDF path is untested).
3. `EMASpeechEngine.render` restarts server+page+worker per part: add a batch/persistent-session API after measuring cost on a device; until then a long book is slow.
4. Per-chapter M4A/MP3; chapter markers in M4A (AVAssetExportSession metadata) — not done.
5. Pronunciation: staged-release triage (Turkish-usage prioritisation needs human/data input), staging D1/Worker rehearsal, main-thread index build and RAM measurements.
6. Device checklist: `SYSTEM-SPEECH-DEVICE-TESTING.tr.md` (22 steps, untouched) plus audiobook cases: interruption/termination mid-job, low disk, 1-hour book, stitched seams by ear, VoiceOver on the new screens, Dynamic Type XXXL, iPad layout.
7. Model prototype only if the owner wants it: steps at the end of `MODEL-EVALUATION.tr.md`.
8. Owner decisions pending: donations/paid voices (nothing implemented), OCR for scanned PDFs, any production Cloudflare release.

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
