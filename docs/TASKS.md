# Task inventory (persistent)

Single source of truth for open work. Status values: **DONE-VERIFIED** (code + automated test run), **PARTIAL**,
**TODO**, **DEVICE** (needs a physical iPhone/VoiceOver), **RESEARCH**. Older documents saying "not done" are not
evidence; every row below was checked against the code on 2026-12-18. "Verified" here means an automated run, never a
physical-device run. Last handoff: [HANDOFF.md](HANDOFF.md).

## Feedback A — system speech and models

| Item | Status | Evidence / notes |
| --- | --- | --- |
| VoiceOver in the app's own UI | PARTIAL — **OPEN FINDING** | Audiobook entry screen, Studio, system-voice screens: Apple audit passes (iPhone and iPad simulator). New audits of the **import-review** and **job-progress** screens (`testAudiobookImportReviewScreenPassesAudit`, `testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone`) and the XXXL review test on iPad are **red**: Apple's `.dynamicType` audit reports "partially unsupported" on a different static text/button every run, only in the first audit pass after the screen changed (seen: chapter title "Metin", "74 karakter", "Listeye dön", section footers, the sheet's "Kapat"). `.sufficientElementDescription` has no finding. The XXXL layout test (`assertButtonsInsideWindow`, buttons reachable) passes on iPhone. Cause not found (tried: removing redundant `accessibilityElement(.combine)`, bounding the audit rect by the sheet, a 2 s settle). Tests were not weakened. Physical VoiceOver: **BEKLEYEN (DEVICE)** |
| EMA as iOS system voice (VoiceOver, Spoken Content, third-party consumers) | DEVICE | Audio Unit extension + provider tests exist (`SpeechProviderTests`, `SystemSpeechPathTests`). 22-step plan: [SYSTEM-SPEECH-DEVICE-TESTING.tr.md](SYSTEM-SPEECH-DEVICE-TESTING.tr.md). Simulator ≠ device |
| WAV export | DONE (build-verified in CI, see HANDOFF) | `ExportFormat.wav` copies the archived 48 kHz mono PCM16 file. WAV *storage* already existed |
| M4A export | DONE (build-verified in CI) | `M4AExporter` (AVAssetExportSession, AAC). Opening of produced file on a device: DEVICE |
| MP3 export | DONE-VERIFIED (pre-existing) | lamejs LGPL component retained, sources/notices bundled. Not touched |
| MP4 caption video | DONE-VERIFIED (pre-existing) | Timing stays "approximate", not word alignment |
| Additional Turkish models | RESEARCH — result recorded | [MODEL-EVALUATION.tr.md](MODEL-EVALUATION.tr.md): none adoptable in the lightweight/offline iOS core today |
| Donations / paid voices | NOT APPROVED | Verified by search: no donation link, StoreKit, subscription or payment code exists in the repo; none added. Owner decision required (and App Store review rules apply to any in-app donation) |
| EkaTech Study VoiceOver | SEPARATE REPO | Checklist: [STUDY-VOICEOVER-CHECKLIST.md](STUDY-VOICEOVER-CHECKLIST.md). `ekatech-study-ios` was not modified |

## Feedback B — audiobook workflow

| Item | Status | Evidence / notes |
| --- | --- | --- |
| Raise 1,000-char limit safely | PARTIAL | Create tab keeps its 1,000 limit (engine input limit). Long text goes through *Uzun metin / sesli kitap* (Create ▸ ⋯ menu): segmenter ≤600 chars/part, manifest, resumable parts. SpeechCore tests pass on Linux (Swift 6.0.3); app build, macOS SpeechCore tests and simulator integration tests passed in CI (HANDOFF) |
| Automatic segmentation | DONE-VERIFIED (logic) | `TextSegmenter`: paragraph → sentence (Turkish abbreviations/ordinals) → clause → word; no loss/reorder tests |
| Resume / cancel / low disk | PARTIAL | `AudiobookManifest` + `AudiobookJob` (part files + atomic manifest, 150 MB free-space guard, pause on background/close). Simulator test: real 2-part job completes, state is rediscovered from disk, a deleted part is detected. Low-disk path and real termination: DEVICE |
| Seam quality (no gaps/repeats) | PARTIAL | `WAVStitcher` trims edge silence and inserts 0.15 s / 0.55 s pauses (unit-tested on synthetic tones). Listening check on real EMA output: DEVICE/human |
| TXT import | DONE-VERIFIED (logic) | UTF-8/BOM/UTF-16/Windows-1254 decoding tests |
| EPUB import | DONE-VERIFIED (logic) | spine order, NCX/nav titles, entity/script handling, DRM refusal tests; deflate path (Compression) only runs on Apple platforms → covered by macOS CI job |
| PDF import | DONE-VERIFIED (simulator; generated PDFs) | PDFKit text layer + outline chapters + reflow; header/footer/page-number and contents-page removal (`PDFPageCleaner`); paragraph inference from short last lines; PDFKit "the- mselves" repair. Fixtures: multi-column with contents/header/footer (33/33 paragraph starts contiguous), row-major two-column (12/12), Turkish with footer and hyphenation. All three PDFs are **generated with reportlab**, not real books; PDFKit's column order on arbitrary layouts is not guaranteed; scanned PDFs refused (no OCR). Real PDFs from the Files app: **BEKLEYEN (DEVICE)** |
| TXT/EPUB real-file import | DONE-VERIFIED (simulator) | Project Gutenberg #1080 TXT (CRLF) and #844 EPUB, unmodified: licence boilerplate stripped, book text kept. Found and fixed: `\r\n` was counted as two line breaks (every Windows TXT line became a paragraph: 609 segments for 39k chars); Gutenberg header/footer was being read aloud |
| User reviews extracted text | DONE (UI) | Chapter list + editable text; build-verified only |
| Single-file book export | PARTIAL | `AudiobookJob.addToLibrary` streams a stitched WAV into the archive; then WAV/M4A/MP3 per existing share flow. MP3 encoding already streams the file in 1152-frame blocks (checked in `MP3Encoder.swift`); long-duration speed on device not measured |
| Per-chapter export | DONE-VERIFIED (simulator) | numbered `NN - Title.wav` / `.m4a` / `.mp3` via share sheet; M4A and MP3 files open with AVAudioPlayer and match the WAV duration (CI simulator; not a device) |
| Chapter markers in one M4A | **PARTIAL — hidden in UI** | `M4AChapterWriter` writes an MPEG-4 audio file plus a timed-metadata track associated as `chap` (QuickTime text-track variant failed: -12712; `.m4a` file type rejects metadata tracks; a hand-written format description crashed the adaptor with an ObjC exception, so the format now comes from the groups). The file is written (3.79 s test book) and has tracks `soun`+`meta` with a `chap` association, **but AVFoundation reads back 0 chapters** (`availableChapterLocales` empty). The button "Tek M4A kitap (bölüm işaretli)" is therefore **removed from the UI**; code and the failing assertions stay in `testRealSynthesisJobCompletesResumesAndStitchesChapters` (red on purpose). Next idea: a real text (`tx3g`) chapter track in an `.mp4`/`.m4b` container written with a correct sample description, or `chpl` atom. Needs a player check on a device (Apple Books) in any case |
| Per-part synthesis cost | DONE-VERIFIED (simulator) — **one open finding** | Measured (CI simulator, ~250-char part, ≈14 s audio): wall 7–9 s of which boot stages ≈3–4 s (≈44 %; soundModel load 1–1.9 s dominates) and synthesis 3–5 s, realtime factor ≈1.66×. `EMASpeechEngine.RenderSession` (one server/page/worker/ONNX load per job) is now used by `AudiobookJob.run`: audio **byte-identical** to single requests (6/6 parts) and **1.54–1.85× faster** over 4 CI runs (1.54, 1.85, 1.59, 1.83; 1.72 in the last), first part still pays the boot. Closed-session refusal and request-during-session refusal verified. **Was open, now fixed and verified in the simulator:** cancel in the middle of a part, then boot again → `wasm RangeError: Out of memory`. After an aborted operation (stop, timeout, error) `EMASpeechEngine` now replaces its `WKWebView` (`recycleWebView()`, same host view and frame) instead of reusing it; `testCancelledSessionLeavesEngineUsableAndOverlapIsRefused` passes (run 50340006677 @ 512cd5b) and the other engine tests did not regress. Real pause/resume of a long job on a device: **BEKLEYEN (DEVICE)** |
| More female/male narrators | RESEARCH | No honest option yet (see model evaluation). No pitch-shifted fake voices added |

## Pronunciation dictionary (items 7–8)

| Item | Status | Evidence |
| --- | --- | --- |
| Recount active rules / candidates | DONE | `App/Resources/EMA/pronunciations.json`: **158** rules. `data/pronunciation/candidates.jsonl.gz`: **40,000** records = 39,990 `needs_review` + 10 `rejected` (Turkish collisions); classes: 37,559 automatic, 2,431 multiple_variants, 10 turkish_collision; **0 human-verified**. Source: CMUdict @ `74790861…` (English), all marked "No auditory review" |
| Staged release flow (no blind activation of 40k) | PARTIAL — blocked on a human | `scripts/pronunciation-review-gate.py`: `--worklist` writes the listening queue CSV (300 rows generated locally, columns incl. `listened(yes)`); new `--import-csv` accepts **only** rows with a verdict, a named reviewer, an ISO date and `listened=yes` and writes nothing if any row is invalid; `--reviews PATH`. 10/10 Python tests. **0 reviewer records exist** (`data/pronunciation/reviews.jsonl` was not created): nobody has listened, so no staged-release batch can be prepared. Still TODO for the owner/reviewer: listen, fill the CSV, import, then follow the runbook. Candidate triage by Turkish-usage frequency still needs data/human input |
| v2 manifest/chunks, ETag, atomic activation, downgrade guard, rollback, personal overrides | DONE-VERIFIED (pre-existing) | `IntegrationTests/PronunciationSyncTests` (11 tests), `cloudflare/pronunciation-api/tests` |
| Staging D1/Worker rehearsal, production commands | TODO | No live deployment assumed; no Cloudflare resources touched in this session |
| Disk quota for leftover chunks | DONE (build-verified; no dedicated unit test) | `trimStaleChunks` keeps ≤32 MiB of stale chunks, rejects manifests >96 MiB total |
| Main-thread first indexing, RAM/startup measurements | DEVICE / TODO | Not measured (see PRONUNCIATION-V2.tr.md) |

## Engine / lightness (item 9) — all DEVICE or TODO
Cancelled-request audio leak, rapid sequential requests, dictionary update during synthesis are covered by existing
`HostLifecycleTests`/`ServiceTests` (native) — re-run in CI; memory-pressure and on-device latency: DEVICE. No battery
or device numbers are claimed.

## Not done on purpose
- **NeuVoice / Supertonic-3 isolated prototype (task 6):** not started. It means executing third-party SDK code in this container, whose network proxy injects Cloudflare/Codemagic/Azure credentials for any process; and nobody is available to judge voice quality. It must never be added to the app; steps remain at the end of [MODEL-EVALUATION.tr.md](MODEL-EVALUATION.tr.md).
- Cloudflare live deployment, payments/donations, paid voices, new models: need the owner's explicit approval; none done.

## CI status
See HANDOFF.md for the last runs and results.
