---
language:
- tr
license: apache-2.0
library_name: onnx
pipeline_tag: text-to-speech
tags:
- turkish
- tts
- text-to-speech
- flow-matching
- dit
- onnx
- pytorch
- offline
- browser-tts
- vocos
datasets:
- cloud0day3/antalia-voice-corpus
- alperiox/alania-tr-250h-24k
---

# 🎙️ Enpe AI TTS — Lightweight Multi-Speaker Turkish TTS (26.3M • 9 Voices • Offline ONNX)

**Enpe AI TTS (Public v1.0)** is a **26.3M-parameter** open-source Turkish Text-to-Speech (TTS) model trained from scratch with **Flow-Matching (OT-CFM) + AdaLN-DiT + Conformer + Numba MAS**.

It includes **9 built-in Turkish voices (5 Male, 4 Female)**, is released under **Apache-2.0** with **zero GPL dependencies (100% commercially usable)**, and runs **directly in a web browser** (even offline) via ONNX Runtime Web + pure JavaScript Vocos ISTFT.

* 🌐 **Live In-Browser Demo (100% Free, Zero Queue):** [Enpe AI TTS Live Demo](https://huggingface.co/spaces/Enpeai/enpe-ai-tts-demo)
* 📦 **Included Weights:** FP32 Studio ONNX (`153 MB`), INT8 6-Step Sway Turbo ONNX (`84 MB`), and PyTorch `.pt` checkpoints.

---

## 🎧 Voice Showcase (Play Directly!)

| Voice | Direct Audio Player |
| :--- | :--- |
| 👩 Female 1 ⭐ **3.72 UTMOS22** | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_kadin_1_1dk.wav"></audio> |
| 👨 Male 4 ⭐ **3.58 Turbo6** | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_erkek_4_1dk.wav"></audio> |
| 👨 Male 3 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_erkek_3_1dk.wav"></audio> |
| 👨 Male 2 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_erkek_2_1dk.wav"></audio> |
| 👨 Male 1 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_erkek_1_1dk.wav"></audio> |
| 👩 Female 4 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_kadin_4_1dk.wav"></audio> |
| 👩 Female 2 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_kadin_2_1dk.wav"></audio> |
| 👨 Male 5 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_erkek_5_1dk.wav"></audio> |
| 👩 Female 3 | <audio controls preload="none" src="https://huggingface.co/Enpeai/enpe-ai-tts/resolve/main/ornekler/enpe_studio_kadin_3_1dk.wav"></audio> |

---

## 📊 Official Freya-TR-Eval Benchmark (495 Turkish Sentences)

Evaluated across all **495 sentences of `freyavoice/freya-tr-eval`** using `tarepan/SpeechMOS:v1.2.0` (**UTMOS22**) and full-band 16 kHz `openai/whisper-large-v3` (**WER / CER**) running strictly on **CPU ONNX (4 threads, no GPU)**:

| Variant | Voice Evaluated | Size | UTMOS22 (495) ↑ | WER ↓ | CER ↓ | Clean Sentences ↑ | CPU Speed (RTF) |
| :--- | :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| **Enpe AI TTS Studio** *(16-step FP32)* | Female 1 (`id=1234`) | 153 MB | **`3.7189`** | **`2.89%`** | **`0.62%`** | **`81.62%`** | **`2.79×`** (`0.358`) |
| **Enpe AI TTS Turbo6** *(6-step Sway INT8)* | Male 4 (`id=435`) | **84 MB** | **`3.5842`** | **`3.02%`** | **`0.70%`** | **`81.62%`** | **`12.19×`** (`0.082`) |

### Global Turkish TTS Comparison (Open-Weight & Cloud Models — Freya-TR-Eval)

| Model | Params / Size | Voices | UTMOS22 ↑ | WER ↓ | Offline Browser | License / Access |
| :--- | :---: | :---: | :---: | :---: | :---: | :--- |
| Yazgı-TTS-1 (`male-01`) | 81M *(613 MB)* | 8 voices | **4.01** | **0.90%** | No (PyTorch) | Apache-2.0 |
| Trendyol-TTS | 2.38B | Multi | 3.82 | 1.16% | No (Heavy GPU) | Open (Research) |
| MMS-TTS (Meta) | 36.3M | 1 voice | 3.79 | 6.38% | Yes | CC BY-NC (Non-commercial) |
| **🏆 Enpe AI TTS Studio** | **26.3M** *(153 MB)* | **9 voices** | **3.7189** | **2.89%** | **Yes (Browser)** | **Apache-2.0 (0 GPL)** |
| Piper (Turkish) | ~16M | 1 / file | 3.71 | 3.41% | Yes (WASM) | GPL-3.0 (`espeak-ng`) |
| Alania-2 | 488M | 11 voices | 3.66–3.67 | 1.15–1.51% | No (API) | Closed API |
| Google Gemini 3.8 Flash-Lite TTS | Cloud | Multi | 3.63 | 1.34% | No (Cloud) | Closed API |
| **⚡ Enpe AI TTS Turbo6** | **26.3M** *(84 MB INT8)* | **9 voices** | **3.5842** | **3.02%** | **Yes (Browser)** | **Apache-2.0 (0 GPL)** |
| Google Gemini 3.8 Flash TTS | Cloud | Multi | 3.53 | 1.23% | No (Cloud) | Closed API |
| Anka TTS | 336M | 1 voice | 3.52 | 1.42% | No | Open |
| Chatterbox Multilingual | 801M | Multi | 3.51 | 1.91% | Heavy | Open |
| ElevenLabs v4 | Cloud | Multi | ~3.30* | 1.43% | No (Cloud) | Closed API |
| EMA Lightning | 8.6M | 1 voice | 3.30 | 1.04% | Yes (ONNX) | Apache-2.0 |
| Antalia-2 Mini | 7.6M | 1 voice | 3.18 | 1.09% | Yes (ONNX) | Apache-2.0 |
| XTTS-v2 | ~470M | Multi | ~2.97 | 3.67% | No | CPML (Non-commercial) |
| Okur v1.0 | 9.8M | 1 voice | 2.93 | 1.81% | Yes (WASM) | Apache-2.0 / CC BY 4.0 |

*Methodology note: Reference scores for external systems are cited from published Freya-TR-Eval evaluations (PatientDesk AI, Yazgı-TTS-1, EMA Lightning, and Okur model cards; ElevenLabs v4 UTMOS ~3.30\* as reported in the EMA Lightning benchmark card). Some external evaluations use 8 kHz-downsampled faster-whisper for WER, whereas Enpe AI TTS was evaluated directly at full-band 16 kHz with `openai/whisper-large-v3`.*

---

## 🧠 Architecture
* **Acoustic Model (`TurkishFlowTTS26M`, 26.32M):** 6× Conformer Encoder (`d=256`) + Detached Duration Predictor + 7× AdaLN-DiT Decoder (`d=384, head_dim=64`, FlashAttention-2 native).
* **Turbo Distillation:** 6-step **Sway Sampling (`s = -0.7`)** Reflow with distilled `CFG = 2.0 → 1.0`.
* **Vocoder:** `charactr/vocos-mel-24khz` (MIT License, 24 kHz, `n_mels=100, n_fft=1024, hop_length=256`).
* **Text Processing:** `normalizer-tr` (Apache-2.0) + Turkish circumflex dictionary (**zero `espeak-ng` / GPL**).

---

## 📜 License, Dataset Attributions & AI Disclosure
Model weights and inference code are released under the **Apache-2.0 License** (`LICENSE`). This project contains **zero GPL-3.0 or CC BY-SA components**. Training data & third-party attributions:
1. `cloud0day3/antalia-voice-corpus` (**CC BY 4.0**)
2. `alperiox/alania-tr-250h-24k` (**CC BY 4.0 derivative**, strictly the `cc-by` subset only; no `cc-by-sa` data was used)
3. `charactr/vocos-mel-24khz` (**MIT License**)
4. `normalizer-tr` by Erdem Tuna (**Apache-2.0 License**)

⚠️ **AI & Ethical Use Notice:** All audio produced by this model is **AI-generated synthetic speech**. Impersonation, fraud, deception, or unauthorized voice misuse is strictly prohibited.
