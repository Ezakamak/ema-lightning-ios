# Architecture

Default inference path:

SwiftUI → SpeechViewModel → SpeechRequest → EMASpeechEngine → WKWebView → module Web Worker → prose preparation + pronunciation hints → bundled normalizer + ONNX CPU/WASM → 48 kHz WAV → AVAudioPlayer.

Apple AVSpeechSynthesizer is a separate **explicitly selected alternative**, never an automatic fallback or a substitute for EMA test output.

| Location | Responsibility |
| --- | --- |
| App/Application | Composition root and foreground lifecycle |
| App/Features/Speech | Engine choice (EMA by default), editor, progress, cancellation and errors |
| Packages/SpeechCore | Request validation (1,000 graphemes per engine request), `SpeechPlan` (long text → engine-sized parts), audiobook/segmentation/WAV/MP4-chapter logic and async engine contract |
| App/Infrastructure/EMASpeechEngine.swift | Main-actor WebKit lifecycle, validated WAV bridge and native playback |
| App/Infrastructure/LoopbackAssetServer.swift | Bundled read-only assets over ephemeral IPv4 loopback HTTP, random path token |
| App/Resources/EMA | Pinned real model graphs, normalizer, CPU runtime, JS pipeline, notices and hashes |
| IntegrationTests | Hosted iOS tests executing the production engine and decoding real WAV with AVFoundation |
| tests/test_offline_engine.py | Linux Chromium inference with all non-loopback requests blocked |

## Runtime choice and offline behavior

This implementation uses ONNX Runtime **Web (WASM)** inside Apple's WKWebView, not a Swift/Objective-C ONNX Runtime binding. This reuses Özcan Çelik's actual frontend/frame planner/decoder pipeline and normalizer WASM, rather than introducing an unverified Turkish frontend port. Only the CPU backend is enabled; it uses one thread and no WebGPU or SharedArrayBuffer requirement.

All assets live in the app bundle. An in-process Network.framework listener is bound to `127.0.0.1` only; it is not a remote inference service or a LAN listener. Standard loopback HTTP allows WebKit to load ES modules and WASM reliably. ATS permits local networking only. A CSP permits scripts, workers and fetches from the same origin, navigation is restricted to the token path, and no external URL occurs in the application bridge/worker. No model requests go to the internet.

The worker loads sessions on first request, retains them for repeated requests, normalizes and chunks Turkish text, runs text/sound/decoder graphs and returns PCM16 WAV. Heavy inference runs outside the Swift/UI thread. WAV output is finite/non-silent checked before native playback. The current version waits for the whole utterance; it does not stream playback. Input is capped at 1,000 characters, output at 180 seconds, and a 180-second operation timeout limits stalled work.

Stop, engine changes and leaving the foreground cancel the worker and stop audio. The next request reloads the worker/page as needed. WebContent termination reports an error and allows restart. Model failure never silently selects Apple's voice. A nonpersistent WebKit data store prevents reliance on a previous online cache.

## Remaining validation

Physical iPhone airplane mode, cold launch after installation, audible quality, memory/thermal behavior and long-text cancellation must be checked on real hardware before a stable release. Browser and simulator inference cannot establish those device properties. See TESTING.md for recorded evidence and limitations.

## Configurable reading

PronunciationStore loads bundled EMA/pronunciations.json and local personal
rules; Settings edits the same instance held by SpeechViewModel/EMASpeechEngine.
A request snapshots its effective dictionary. Structured WKWebView arguments
pass literal rules through the bridge to the worker; text-preparation.js applies
prose formatting and longest whole-word hints before the unchanged normalizer.
Personal text is not inserted into JavaScript source. History/captions keep the
original request, and diagnostics omit the dictionary content.

The persistent on-screen WebKit host (38×26) is the wave in the control strip,
which lies outside the navigation and is created once. It stays in the window
whatever page or sheet is open, and host attachment/deadline validation remains
active.

## One page, one strip (1.5.0)

`RootView` holds a `NavigationStack` with the library as its root and the page on
top; the app opens on the page. `PageModel` is the only navigation state. The page
is one `UITextView` (`PageTextView`) for writing and for reading: sentences come
from `PassageMap`, the sentence being heard from `Player.passage`. `Dock` shows one
of five states (empty, ready, preparing, transport, elsewhere) derived from the
page, the text and the player; there is no separate player screen.

`Player` owns what is heard, whatever its source: a text that is still being
rendered, a recording or a book. It drives `StreamingPlayback`, the lock screen
(`NowPlaying`), Magic Tap and the sleep timer, and keeps the place of every track
(`ListeningProgress`). `SpeechViewModel` makes the audio: it renders the parts that
the player asks for. At normal speed the audio does not pass through the speed unit.

## Which engine speaks in the app (1.5.0)

`EngineRouting` (SpeechCore, pure) orders the engines for every request:
WebAssembly in WebKit where it exists, Core ML first for Enpe voices in builds that
carry the converted models, ONNX Runtime in the app process (`NativeVoiceRenderer`)
otherwise. A probe in the idle web view answers whether WebAssembly exists before
anything starts; Lockdown Mode removes it. A failure of one engine moves the same
request to the next one before anything was heard; failures of the text itself do
not. When the app leaves the screen, iOS suspends the web content process, so the
part in progress is made again by the native engine and the text goes on. A web
session stays warm for two minutes after a text.

## Native engine and system voice (1.3.0)

Studio keeps the WebKit/WASM engine. The system voice is a separate Audio Unit extension process running `EMANativeCore` (see `docs/NATIVE-ENGINE.md`). The two processes share only the pronunciation snapshot through the App Group container. The extension never uses WebKit, networking or UI frameworks; `scripts/check-repository.py` enforces that with forbidden-token checks.

