# Optional voice: Antalia-2 Mini 1.0.1

These files describe the **optional, user-downloaded** Antalia-2 Mini voice. It is not part of the bundled EMA engine.

## What is used, from where

- **Model weights** (text, cond, flow, vocoder graphs, fp32, ONNX opset 17) and `manifest.json`: Hugging Face Space
  `cloud0day3/antalia-mini`, revision `b85000d2c360a531b403e6142829de6f0f858c71`, folder `models/`. The graphs are exported from the
  weights of the model repository `cloud0day3/antalia-mini` (revision `83e793c5d487c9f3e9ffc911786090acb536ec9a`, release 1.0.1).
  The files are downloaded **unchanged** and verified against a pinned size and SHA-256 (`App/Infrastructure/VoicePack.swift`).
- **Text frontend data** `frontend-data.json.gz` (Turkish text normaliser lexicon, vocabulary subset and CMU respellings): same Space,
  `assets/`. It is partly derived from the CMU Pronouncing Dictionary; its notice is reproduced below.
- **Code**: `alt/antalia-engine.js` (from `js/tts.js`) and `alt/antalia-frontend.js` (from `js/frontend.js`) of that Space, vendored
  at the revision above. The only changes are a header and one added function, `loadFrontendFromBytes`, in the frontend (the app
  reads the verified file itself instead of fetching a URL). `alt/antalia-pipeline.js` and `alt/antalia-worker.js` are new code of this
  app (Apache-2.0): file loading, user pronunciation respelling, WAV encoding and the Worker message protocol.
- **Runtime**: the ONNX Runtime Web 1.30.0 WASM build (MIT) that already ships with the app. The Space's own vendored runtime is not used.
- The Python package `antalia-mini` and its `cmudict` dependency (listed on PyPI as GPL-3.0-or-later) are **not** used or distributed.

## Licence

The model weights, the inference code and the text normaliser are licensed under the **Apache License 2.0** by PatientDesk AI
(Copyright 2026 PatientDesk AI); full text in `antalia-mini-LICENSE`. The model card is kept unchanged in `antalia-mini-model-card.md`.
The authors state that the voice is a synthetic male voice (not a real person), that no recordings of real speakers were used in
training, and that the training audio was generated with VoxCPM2 (OpenBMB, Apache-2.0). Training code and data are not public.
No endorsement by the authors is implied.

## Authors' NOTICE (repository `cloud0day3/antalia-mini`)

Antalia-2 Mini, Copyright 2026 PatientDesk AI. The code, the text normaliser and the model weights are licensed under the Apache
License, Version 2.0. The text normaliser (vendored from turkish-tts commit 3ed2e60) is under the same licence. The model weights
were trained on synthetic speech generated with VoxCPM2 (OpenBMB, Apache-2.0). The model reimplements published methods
(Glow-TTS, Matcha-TTS, flow matching, shortcut models, adaLN-single, ConvNeXt, Vocos, HiFi-GAN's multi-period discriminator,
UnivNet's multi-resolution discriminator, RoPE, SwiGLU); no code from those projects is included.

## CMU Pronouncing Dictionary notice (required for `frontend-data.json.gz`)

The following notice is reproduced from the NOTICE.txt of the Space `cloud0day3/antalia-mini`:

Copyright (C) 1993-2015 Carnegie Mellon University. All rights reserved.

Redistribution and use in source and binary forms, with or without
modification, are permitted provided that the following conditions
are met:

1. Redistributions of source code must retain the above copyright
   notice, this list of conditions and the following disclaimer.
   The contents of this file are deemed to be source code.

2. Redistributions in binary form must reproduce the above copyright
   notice, this list of conditions and the following disclaimer in
   the documentation and/or other materials provided with the
   distribution.

This work was supported in part by funding from the Defense Advanced
Research Projects Agency, the Office of Naval Research and the National
Science Foundation of the United States of America, and by member
companies of the Carnegie Mellon Sphinx Speech Consortium. We acknowledge
the contributions of many volunteers to the expansion and improvement of
this dictionary.

THIS SOFTWARE IS PROVIDED BY CARNEGIE MELLON UNIVERSITY ``AS IS'' AND
ANY EXPRESSED OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO,
THE IMPLIED WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR
PURPOSE ARE DISCLAIMED.  IN NO EVENT SHALL CARNEGIE MELLON UNIVERSITY
NOR ITS EMPLOYEES BE LIABLE FOR ANY DIRECT, INDIRECT, INCIDENTAL,
SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT NOT
LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE,
DATA, OR PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY
THEORY OF LIABILITY, WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT
(INCLUDING NEGLIGENCE OR OTHERWISE) ARISING IN ANY WAY OUT OF THE USE
OF THIS SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.

## AI disclosure and responsible use

Audio produced by this voice is **AI-generated synthetic speech**. The model card asks users to tell listeners when they hear a
synthetic voice, not to impersonate real people or make speech that could be mistaken for a real person's statement, and not to use
it for fraud, harassment or deceptive calls. The app shows this notice before the download and in the voice settings.

## Known limitations (model card)

One voice and one speaking style; Turkish only; very short interjections on their own can sound flat; some Roman numerals, ordinals
and foreign names can be read wrongly; long texts are read in chunks and prosody does not carry across chunks. The quality numbers
in the card are automatic benchmark scores, not listening tests.
