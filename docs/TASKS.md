# Task inventory (persistent)

Single source of truth for open work. Status values: **DONE-VERIFIED** (code + automated test run), **PARTIAL**,
**TODO**, **DEVICE** (needs a physical iPhone/VoiceOver), **RESEARCH**. Older documents saying "not done" are not
evidence; every row below was checked against the code on 2026-12-18. "Verified" here means an automated run, never a
physical-device run. Last handoff: [HANDOFF.md](HANDOFF.md).

## Feedback A — system speech and models

| Item | Status | Evidence / notes |
| --- | --- | --- |
| VoiceOver in the app's own UI | PARTIAL | `AccessibilityUITests` (Apple audit, XXXL Dynamic Type) 3/3 pass in CI incl. the audiobook entry screen (only `.sufficientElementDescription`; deeper screens/import-review/job states not audited). Physical VoiceOver: DEVICE |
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
| PDF import | DONE-VERIFIED (simulator, generated PDFs) | PDFKit text layer + outline chapters + reflow; scanned (image-only) PDF refused (no OCR). Not yet run on real-world books (multi-column, TOC) |
| User reviews extracted text | DONE (UI) | Chapter list + editable text; build-verified only |
| Single-file book export | PARTIAL | `AudiobookJob.addToLibrary` streams a stitched WAV into the archive; then WAV/M4A/MP3 per existing share flow. MP3 encoding already streams the file in 1152-frame blocks (checked in `MP3Encoder.swift`); long-duration speed on device not measured |
| Per-chapter export | DONE-VERIFIED (simulator) | numbered `NN - Title.wav` or `.m4a` via share sheet; M4A files open and match duration in the simulator test. Per-chapter MP3: TODO |
| Per-part synthesis cost | TODO | `EMASpeechEngine.render` boots the loopback server + page + worker for each part. A batch/persistent-session API would be much faster for books; measure on device before optimizing |
| More female/male narrators | RESEARCH | No honest option yet (see model evaluation). No pitch-shifted fake voices added |

## Pronunciation dictionary (items 7–8)

| Item | Status | Evidence |
| --- | --- | --- |
| Recount active rules / candidates | DONE | `App/Resources/EMA/pronunciations.json`: **158** rules. `data/pronunciation/candidates.jsonl.gz`: **40,000** records = 39,990 `needs_review` + 10 `rejected` (Turkish collisions); classes: 37,559 automatic, 2,431 multiple_variants, 10 turkish_collision; **0 human-verified**. Source: CMUdict @ `74790861…` (English), all marked "No auditory review" |
| Staged release flow (no blind activation of 40k) | PARTIAL | `scripts/pronunciation-review-gate.py`: human-listening gate + `--worklist` CSV queue (tested, 0 approvals now). Still TODO: Needs: candidate triage by Turkish-usage frequency, English-only filtering, per-batch human listening log. Do not create reviewer records without real listening |
| v2 manifest/chunks, ETag, atomic activation, downgrade guard, rollback, personal overrides | DONE-VERIFIED (pre-existing) | `IntegrationTests/PronunciationSyncTests` (11 tests), `cloudflare/pronunciation-api/tests` |
| Staging D1/Worker rehearsal, production commands | TODO | No live deployment assumed; no Cloudflare resources touched in this session |
| Disk quota for leftover chunks | DONE (build-verified; no dedicated unit test) | `trimStaleChunks` keeps ≤32 MiB of stale chunks, rejects manifests >96 MiB total |
| Main-thread first indexing, RAM/startup measurements | DEVICE / TODO | Not measured (see PRONUNCIATION-V2.tr.md) |

## Engine / lightness (item 9) — all DEVICE or TODO
Cancelled-request audio leak, rapid sequential requests, dictionary update during synthesis are covered by existing
`HostLifecycleTests`/`ServiceTests` (native) — re-run in CI; memory-pressure and on-device latency: DEVICE. No battery
or device numbers are claimed.

## CI status
See HANDOFF.md for the last runs and results.
