# Task inventory (persistent)

Single source of truth for open work. Status values: **DONE-VERIFIED** (code + automated test run), **PARTIAL**,
**TODO**, **DEVICE** (needs a physical iPhone/VoiceOver), **RESEARCH**. Older documents saying "not done" are not
evidence; every row below was checked against the code on 2026-12-18. "Verified" here means an automated run, never a
physical-device run. Last handoff: [HANDOFF.md](HANDOFF.md).

## Feedback A — system speech and models

| Item | Status | Evidence / notes |
| --- | --- | --- |
| VoiceOver / Dynamic Type in the app's own UI | PARTIAL — **OPEN FINDING (simulator)** | Passing on iPhone and iPad simulator: audiobook entry screen, Studio, system-voice screens, XXXL read-button reachability; iPhone: `testAudiobookScreensAtLargestAccessibilityTextSize`. Apple's `.dynamicType` audit still reports "partially unsupported" in the **first pass** on one element of the **import-review** and **job-progress** screens (`testAudiobookImportReviewScreenPassesAudit`, `testAudiobookJobProgressScreenPassesAuditWhileRunningAndWhenDone`; iPhone + iPad) and "unsupported" with no element once on iPad XXXL. The element differs per run ("74 karakter", footer text, "Listeye dön", the system "Kapat" nav-bar button, which does not scale by system design). **Direct evidence that the texts do scale** (`testAudiobookReviewTextsReallyGrowAtLargestAccessibilityTextSize`, iPhone run 50350399130 passed): chapter size 14.3→51.3 pt, section footer 61.7→566.7 pt, default→AccessibilityXXXL; iPad: chapter title 20.5→63.5, size 14.5→51.5. No `dynamicTypeSize` cap exists in the app. Latest change: one unchecked warm-up audit before the four checked passes (a real finding repeats in every pass, so none is hidden). New audits of History, Settings and the pronunciation dictionary (default size and XXXL) are added: **result pending in CI**. Tests not deleted or weakened. Physical VoiceOver / Dynamic Type: **BEKLEYEN (DEVICE)** |
| EMA as iOS system voice (VoiceOver, Spoken Content, third-party consumers) | DEVICE | Audio Unit extension + provider tests exist (`SpeechProviderTests`, `SystemSpeechPathTests`). 22-step plan: [SYSTEM-SPEECH-DEVICE-TESTING.tr.md](SYSTEM-SPEECH-DEVICE-TESTING.tr.md). Simulator ≠ device |
| WAV export | DONE (build-verified in CI, see HANDOFF) | `ExportFormat.wav` copies the archived 48 kHz mono PCM16 file. WAV *storage* already existed |
| M4A export | DONE (build-verified in CI) | `M4AExporter` (AVAssetExportSession, AAC). Opening of produced file on a device: DEVICE |
| MP3 export | DONE-VERIFIED (pre-existing) | lamejs LGPL component retained, sources/notices bundled. Not touched |
| MP4 caption video | DONE-VERIFIED (pre-existing) | Timing stays "approximate", not word alignment |
| Additional Turkish models | RESEARCH — result recorded, **nothing added** | [MODEL-EVALUATION.tr.md](MODEL-EVALUATION.tr.md): licences, sizes, voices, plus **measured** Supertonic-3 numbers (Linux x86, offline sandbox, not a phone): 398 MB FP32, ≈607 MB peak RSS, RTF 0.30–0.34 (1 thread, 8 steps) / ≈0.16 (4 threads), ≈11× EMA's size, OpenRAIL-M obligations (usage terms, "machine-generated" disclosure). Battery not measured. Adding it needs the owner's explicit approval; no model was integrated |
| Donations / paid voices | NOT APPROVED | Verified by search: no donation link, StoreKit, subscription or payment code exists in the repo; none added. Owner decision required (and App Store review rules apply to any in-app donation) |
| EkaTech Study VoiceOver | SEPARATE REPO | Checklist: [STUDY-VOICEOVER-CHECKLIST.md](STUDY-VOICEOVER-CHECKLIST.md). `ekatech-study-ios` was not modified |

## Feedback B — audiobook workflow

| Item | Status | Evidence / notes |
| --- | --- | --- |
| Raise 1,000-char limit safely | DONE (logic verified on Linux; real-engine tests added, **result pending in CI**) | The Create box no longer shows or enforces 1,000. `SpeechPlan` (SpeechCore) keeps `SpeechRequest.maximumLength = 1_000` untouched (the engine's safe per-request limit) and splits longer text with `TextSegmenter` (≤600 chars/part); `SpeechViewModel.speakLong` renders the parts in the background through an ephemeral resumable `AudiobookJob` (one render session), joins them with the streaming `WAVStitcher` into **one** history recording, plays it and removes the temporary part files; **Durdur** cancels and leaves no recording. Apple system voice: parts are spoken in order. Box ceiling 200,000 characters (≈4 h); beyond that the message points to the audiobook mode, which keeps file import, chapters, pause/resume, and per-chapter/M4A/MP3 export. Tests: `SpeechPlanTests` (6, Linux), `LongTextQuickModeTests` (4: split order/limit with injected action, ceiling message, real EMA 2-part join, stop/cancel) |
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
| Chapter markers in one M4A | **DONE-VERIFIED (simulator readback) — button restored** | `M4AChapterWriter` writes the AAC audio with AVAssetWriter and then adds a real QuickTime/ffmpeg-style `text` chapter track (`tref/chap`) with `MP4ChapterTrack` (SpeechCore, byte-compared against ffmpeg-made fixtures; 79 SpeechCore tests pass on Linux). Streaming file-to-file rewrite: memory O(moov), 1 MiB copy blocks, 200 MB synthetic tests (peak RSS growth 0 MB on Linux). CI run 50350399130 on the iPhone simulator: `M4A-CHAPTERS count=2 titles=["Bir","İki"] starts=["0.00","1.43"]`, tracks `soun`+`text`, `chapterLocales=["tr"]`, `testRealSynthesisJobCompletesResumesAndStitchesChapters` **passed**. (Earlier failures: `.m4a` writer rejects a metadata track; timed-metadata track read back 0 chapters; hand-written format description crashed with an ObjC exception.) **Not verified: Apple Books / a real player on a device (DEVICE).** Limit: files ≥ 4 GB (32-bit offsets) are refused with an error |
| Per-part synthesis cost | DONE-VERIFIED (simulator) — **one open finding** | Measured (CI simulator, ~250-char part, ≈14 s audio): wall 7–9 s of which boot stages ≈3–4 s (≈44 %; soundModel load 1–1.9 s dominates) and synthesis 3–5 s, realtime factor ≈1.66×. `EMASpeechEngine.RenderSession` (one server/page/worker/ONNX load per job) is now used by `AudiobookJob.run`: audio **byte-identical** to single requests (6/6 parts) and **1.54–1.85× faster** over 4 CI runs (1.54, 1.85, 1.59, 1.83; 1.72 in the last), first part still pays the boot. Closed-session refusal and request-during-session refusal verified. **Was open, now fixed and verified in the simulator:** cancel in the middle of a part, then boot again → `wasm RangeError: Out of memory`. After an aborted operation (stop, timeout, error) `EMASpeechEngine` now replaces its `WKWebView` (`recycleWebView()`, same host view and frame) instead of reusing it; `testCancelledSessionLeavesEngineUsableAndOverlapIsRefused` passes (run 50340006677 @ 512cd5b) and the other engine tests did not regress. Real pause/resume of a long job on a device: **BEKLEYEN (DEVICE)** |
| More female/male narrators | RESEARCH | Supertonic-3 offers F1–F5 / M1–M5 (31 languages incl. Turkish) but is heavy and licence-bound (see model evaluation); voice quality was never listened to. No pitch-shifted fake voices added |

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
- **NeuVoice / Supertonic-3 in the app:** not added (owner approval required). A measurement-only study was done without running any third-party code: own ONNX Runtime runner (`docs/research/supertonic-runner.py`), network-less sandbox, results in [MODEL-EVALUATION.tr.md](MODEL-EVALUATION.tr.md). Voice quality and phone measurements remain DEVICE/human.
- Cloudflare live deployment, payments/donations, paid voices, new models: need the owner's explicit approval; none done.

## CI status
See HANDOFF.md for the last runs and results.
