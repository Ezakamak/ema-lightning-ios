# User feedback backlog — 2026-12-17

Source: user support emails dated 30 November, 10 December, 16 December and 17 December 2026. Anonymized because this repository is public. This is a backlog, not authorization to implement all features. Claude/Codex: inspect current implementation before marking any item complete; report feasibility, licensing, memory, storage and performance implications. Preserve lightweight, offline, free and ad-free product goals.

## Feedback A — system speech and models
- [ ] Verify existing VoiceOver system voice support (reported working after update; not code-verified).
- [ ] Verify Speak/Read and third-party system speech support.
- [x] Evaluated (no adoption; see `docs/MODEL-EVALUATION.tr.md`) additional Turkish models: `Trendyol/Trendyol-TTS`, `emrekoc/trendyol-tts-mlx`, `thelamapi/neuvoice` (reported Supertonic-3 based, multilingual). Verify claims and device resource usage before adoption.
- [x] WAV export (2026-12-18, build/CI-verified; WAV *storage* already existed).
- [x] M4A export (2026-12-18, AVAssetExportSession; device open-check pending).
- [ ] Consider optional donations; preserve free core features. Optional paid NeuVoice was a user suggestion, not an approved decision. If paid, consider free beta access for volunteer testers.
- [ ] Cross-project request: EkaTech Study should support VoiceOver — separate repo; checklist in `docs/STUDY-VOICEOVER-CHECKLIST.md`; not changed here.

## Feedback B — audiobook workflow
- [ ] More female and male narrator voices — no verified adoptable model yet (`docs/MODEL-EVALUATION.tr.md`).
- [~] Long text: Create tab keeps the 1,000-character engine limit; long text goes through the new segmented audiobook flow (`docs/TASKS.md`).
- [~] Direct TXT, EPUB and PDF import: implemented, text-layer PDFs only (no OCR); device/real-file validation pending.
- [x] Automatically segment long text for synthesis (`TextSegmenter`, tested).
- [~] Single file (via archive → WAV/M4A/MP3) and per-chapter WAV files implemented; chunked MP3 for very long books and M4A/MP3 per chapter remain TODO.
- [ ] Continue improving VoiceOver accessibility.
- Goal: convert books for which users have narration rights into natural-sounding audiobooks.

## Suggested priorities (not approved commitments)
- P0: accessibility audit and regression tests.
- P1: evaluate models, long-text limits, segmentation and document imports.
- P2: MP3/WAV/M4A export and audiobook workflow.
- P3: optional donations, only if approved.

Do not treat unchecked items as verified missing features. Do not introduce paid features without owner approval. Keep this document updated as work is verified.


Legend added 2026-12-18: `[x]` done and automatically verified, `[~]` partly implemented. Nothing above is verified on a physical device. Full inventory: `docs/TASKS.md`.
