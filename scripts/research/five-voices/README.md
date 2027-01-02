# Research scripts for Ahenk Cep, Seda, Okur, Neo Axion Nano and Enpe Studio

Results: `docs/NEW-VOICES-2027-01.tr.md`. Nothing here runs in the app.

`VOICES_SRC` points to a folder with the pinned downloads:

* `m/ahenk` ozgurguler/ahenk-cep-tr @ f8782a9b, `m/seda` atasoglu/seda-tts-v0.1 @ 2c83ccb2, `m/okur` ahakan/okur-tts @ 0c1ae1a9, `m/neo` northeasterlyone/neo-axion-nano @ 5142c417,
  `m/enpe` Enpeai/enpe-ai-tts @ 45d601af (Hugging Face)
* `src/ahenk-turkish-tts` @ a27c48e, `src/okur-tts` @ 0889eda (GitHub; build `frontend-rs` with `--features cli`), `src/whl/sedalib-1.5.0-py3-none-any` (PyPI, unpacked)
* for `score.py`: `src/speechmos` (github.com/tarepan/SpeechMOS) and `work/utmos.pt` (its release v1.0.0)

Python 3.13, torch 2.16.0 (CPU), onnx 1.24.0, onnxruntime 1.30.0, onnxscript 0.7.2, tokenizers 1.0.1, normalizer-tr 0.8.0, numpy, soundfile; scoring also librosa, faster-whisper, jiwer.

| Script | What it does |
|---|---|
| `build_neo_graphs.py`, `export_neo.py` | the two graph files in `App/Resources/EMA/alt/neo` (**shipped**) |
| `make_tables.py` | `AhenkLexicon.swift` and `NeoLexicon.swift` from the publishers' word lists (**shipped**) |
| `make_golden.py`, `make_audio_golden.py` | test fixtures from the publishers' front ends and the same networks in Python |
| `pipes.py`, `frontends.py` | reference pipelines in numpy |
| `convert.py`, `build_packs.py` | FP16 and INT8 variants for the comparison (not shipped) |
| `render.py`, `score.py`, `texts.json` | audio of a variant; UTMOS22 and Whisper error rates |
