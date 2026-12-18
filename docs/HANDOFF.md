# Handoff — 2026-12-18, second session (continuation)

Branch: `claude/adoring-franklin-fidz3s` (not merged, **no PR**). Authoritative task list: [TASKS.md](TASKS.md).
Rules that still apply: `AGENTS.md` (never skip/weaken tests; no device claims; signing secrets untouched; bundle id fixed; nothing released).
Nothing on Cloudflare (live, D1, Workers) was touched; no payments/donations/paid voices/new models; `ekatech-study-ios` untouched.

## Was GitHub Actions used? Yes — and why
Owner instruction for this repo: Actions are unlimited, run `native-speech-provider.yml` and `pronunciation.yml` (workflow_dispatch) after changes and read the logs. Simulator tests cannot be run on this Linux container, so Actions was the only way to run them. Every red run was read before the next dispatch. Wasted runs, honestly: one (50298807797) for a UITests compile error I introduced; two iPhone jobs died on runner `simctl` timeouts before any test ran (fixed in `scripts/boot-sync-simulator.py`: retries for `simctl list`, tolerated `simctl boot` timeout).

## What was done this session
1. **Real-file import** (`IntegrationTests/DocumentImportFixtureTests.swift`, fixtures in `IntegrationTests/Fixtures/` with `README.md` for sources/licences): bugs found and fixed — CRLF counted twice (every line a paragraph), Project Gutenberg licence read aloud (`ProjectGutenberg.strip`, also in `EPUBReader`), PDF running headers/footers/page numbers/contents pages (`PDFPageCleaner`), PDF paragraph inference, PDFKit `the- mselves` repair. `DocumentCleanupTests` (15) → SpeechCore 55/55 on Linux.
2. **Render cost + session** (`RenderCostMeasurementTests`): measured, then `EMASpeechEngine.RenderSession` (+ `bridge.js`/`worker.js` session API, `ASSETS.json` hashes updated, `check-repository.py` passes) used by `AudiobookJob.run`.
3. **Per-chapter MP3** done and verified (simulator). **Single M4A with chapter markers: not working** (see TASKS.md; button hidden).
4. **Pronunciation**: worklist CSV with `listened(yes)` + `--import-csv` human-only gate; runbook step updated. **0 approvals, no reviewer records created.**
5. **Accessibility**: new audits for review and job screens, XXXL test, iPad job (`ipad-accessibility` in the native workflow, `EMA_SIMULATOR_FAMILY=iPad`). Result: findings, not green (below).
6. **NeuVoice/Supertonic prototype: not done**, on purpose (reason in TASKS.md).

## Final CI state (simulator = **not a device**)
Latest code run: [Native · 50340006677 @ 512cd5b](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50340006677): build/IPA/Linux/declarations jobs success; the cancel→boot OOM is **fixed** (web view recycled after an aborted operation) and `testCancelledSessionLeavesEngineUsableAndOverlapIsRefused` passes; session test 1.58× with identical audio. Still red there: the chapter-readback test and the Dynamic Type audits listed below. The table below is the earlier head `6119d99`.
| Run | Result |
| --- | --- |
| [Native · 50320239555 @ 6119d99](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50320239555) | success: repository validation, extension declarations, native core on Linux, iOS build + embedded extension, unsigned IPA. **failure**: iPhone simulator job and iPad job (tests below) |
| [Pronunciation swift_only · 50320243851 @ 6119d99](https://github.com/Ezakamak/ema-lightning-ios/actions/runs/50320243851) | success |

iPhone simulator, passing: all 5 `DocumentImportFixtureTests` (EPUB 4 chapters, TXT CRLF, multi-column PDF, row-major PDF 12/12, Turkish PDF), `testPDFWithTextLayer…`, `testTXTImport…`, `testPerPartRenderCostBreakdown`, `testRenderSessionIsIdenticalFasterAndRecoversFromCancel` (identical audio; 1.72× in this run), audiobook entry screen audit, XXXL read button, Studio/system-voice audits. `SpeechProviderTests`/`SystemSpeechPathTests` skipped by the simulator as before.

**Red, on purpose (real findings, tests not weakened):**
- `testRealSynthesisJobCompletesResumesAndStitchesChapters` — only the 3 chapter-readback assertions fail (AVFoundation reads 0 chapters from the written file); WAV/M4A/MP3 per-chapter and resume checks pass.
- `testAudiobookImportReviewScreenPassesAudit`, `testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone` (iPhone and iPad), `testAudiobookScreensAtLargestAccessibilityTextSize` (iPad) — Dynamic Type audit; element differs every run.

## Still PENDING / BEKLEYEN (needs a physical device or a human)
- Physical iPhone and iPad: VoiceOver on the new screens, real Dynamic Type/iPad layout, Audio Unit/system speech (`SYSTEM-SPEECH-DEVICE-TESTING.tr.md`, 22 steps).
- Listening to stitched audiobook seams; a 1-hour book; memory, latency, battery; pause/resume after a long job on a device (the simulator OOM after a cancel is fixed, device untested).
- Real EPUB/PDF from the Files app (fixtures are public-domain files and **generated** PDFs).
- Opening the per-chapter M4A/MP3 files in real players.
- Pronunciation: a human must listen; then import the CSV and follow the runbook. Owner decisions: donations/paid voices, OCR, production Cloudflare release.

## Suggested next steps
1. Chapters in one M4A: try a real text chapter track (`tx3g`) in `.mp4`/`.m4b`, verify `availableChapterLocales`, then restore the button (commented in `AudiobookView.swift`).
2. (done) Cancel → boot OOM fixed by recycling the web view.
3. Dynamic Type audit: reproduce locally in Xcode on the review/job screens (the element changes per run; likely SwiftUI List re-layout during the audit's size toggling), then fix at the source.
4. Everything in the device list above.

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
