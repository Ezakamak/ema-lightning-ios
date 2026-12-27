> Maintainer preference: test/build/package operations run in GitHub Actions.
> Full package and simulator tests are now opt-in with workflow_dispatch → run_tests.
> The pronunciation/UI follow-up is committed with CI skipped: no test or build
> result is claimed for it. The previous Studio run built successfully but its
> iOS job was cancelled at the maintainer's request.

# EMA inference validation

## Repeatable tests

- `python3 scripts/check-repository.py`: source packaging and SHA-256 inventory of all offline model/runtime/license files.
- `swift test --package-path Packages/SpeechCore`: Turkish Unicode/input boundary tests (macOS with Swift).
- `scripts/test-ios-integration.sh`: hosted iOS Simulator tests of the production WKWebView/loopback/worker pipeline. Actual model-generated WAV is validated for 48 kHz, duration, sample count, energy and Apple AVAudioPlayer decode; numeric Turkish normalization and cancellation/restart are checked. WAV attachments are retained in `ios-integration-results`.
- `scripts/build-unsigned-ipa.sh 0.1.0`: builds the device IPA and verifies every asset hash inside the resulting ZIP. No signing secrets needed.
- `python3 tests/test_offline_engine.py`: Linux with Python Playwright and `/usr/bin/chromium`. Starts a loopback-only asset server, blocks and records every non-loopback request, uses a fresh browser context and runs actual text/sound/decoder sessions. Saves WAVs and JSON under `build/offline-engine/`. It is not an iOS test.

## Simulator compatibility note

The Xcode 16.4 / iOS 18.5 simulator failed before running any tests because of missing `libswiftWebKit.dylib`, matching [WebKit bug 293831](https://bugs.webkit.org/show_bug.cgi?id=293831). The integration test command applies the documented `IPHONEOS_DEPLOYMENT_TARGET=18.4` workaround **only to simulator test builds**. Device IPA archives still target iOS 17. This simulator run therefore does not establish iOS 17 device compatibility. No tests are skipped to apply this workaround. The simulator is booted explicitly, tests launch without attaching a debugger and simulator binaries use ad-hoc signing (no Apple identity/certificate). This avoids an observed hosted-runner stall waiting for the debugger before any test started. Device archives remain unsigned. The hosted test job uses GitHub’s supported `macos-15-intel` image to separate simulator launch behavior from the ARM runner stalls observed in earlier attempts; the device build job still produces ARM64 iOS archives.

## Observed locally (2026-11-09)

Real packaged FP32 ONNX models + normalizer + Runtime Web 1.30.0 produced:

| Input | Audio samples / 48 kHz | RMS | Normalization |
| --- | --- | --- | --- |
| Merhaba dünya. | 42,240 (0.88 s) | 0.0603 | merhaba dünya. |
| Saat 14:30, fiyat 125 TL. İstanbul ve Iğdır. | 209,280 (4.36 s) | 0.0593 | saat on dört otuz, fiyat yüz yirmi beş türk lirası. istanbul ve ığdır. |
| Çağrı, güzel bir öğleden sonra görüşürüz! | 109,440 (2.28 s) | 0.0751 | çağrı, güzel bir öğleden sonra görüşürüz! |

All outputs were finite, non-silent mono PCM16 WAV at 48 kHz. No non-loopback request occurred; cold start did not use downloaded/cached browser assets. Cancellation rejected the active request and a fresh worker produced audio afterward. These checks validate inference and waveform structure, not perceptual quality or bit identity with Python's different random generator.

GitHub iOS test/build results are recorded in the PR and Actions run. A green run is required before the new IPA is described as built successfully; this file alone is not proof of a CI result.

## Not performed here

No physical iPhone is attached. Real airplane-mode cold launch/playback, listening-based intelligibility/voice comparisons, Bluetooth/headphone interruptions, device memory/thermal/battery measurements and extended stress tests have not been performed. The simulator cannot substitute for these checks. Do not report this as a device-verified finished product.

## Physical-device acceptance checklist

1. Sign/install the new IPA, choose EMA (default), enable airplane mode and disable Wi-Fi/Bluetooth explicitly. Force-quit and cold launch; no prior model download should be needed.
2. Read the three phrases above; confirm Canberk's EMA voice rather than the Apple system voice. Repeat with numbers, dates, currency, Turkish characters and punctuation.
3. Stop during model loading, synthesis and playback; start again. Switch to the explicitly labeled Apple alternative and back.
4. Background/foreground the app, test missing/system voices, incoming audio interruptions and a 1,000-character text. Record device, iOS, peak memory, first-audio time and any termination.
5. Attach results to the PR before publishing a stable release; retain unsuccessful cases as well.

## Live diagnostics regression suite (0.2.0)

Core tests exercise all 20 stage transitions, measured durations, cancellation, first-failure retention, stale request rejection and report redaction. Hosted integration tests retain actual ONNX synthesis and add synchronous ViewModel receipt/error recovery, an unattached WebView deadline, Worker script/constructor errors, absent ready handshake, unresolved promise and bridge timeout cases. UI tests tap the actual production Read control and reproduce the old automatic Form row in a DEBUG-only fixture. The fixture workers generate errors or no reply; they never generate substitute audio, and production does not select them.

The final CI run and IPA link are recorded in the diagnostics PR. Physical iPhone 15 Pro Max / iOS 27 validation is pending. See [Turkish device diagnostics guide](DEVICE-DIAGNOSTICS.tr.md).

## 1.4.1 (36.1)

`native-speech-provider.yml` runs everything below; a single class can be run with its input `focused_tests` (`build` compiles only), on a
chosen device and iOS version.

| What | Where | Class |
|---|---|---|
| Player: speed, seek, waiting for a part, places, sleep timer, lock screen text | simulator, offline rendering | `PlayerTests`, `StreamingPlaybackTests` |
| Native route: Lockdown Mode web view, failing web engine, background, warm engine, stop, downloaded voices | simulator | `NativeEngineRouteTests` |
| The audio unit of the speech extension, run in the test process: sound, markers, cancelling, several units, a deleted voice | simulator | `ProviderAudioUnitTests` |
| Core of the extension: engine store, memory limits, crash guard with a second process that is killed, request parsing; also with the thread and address sanitizers | Linux | `Packages/EMANativeCore/Tests` |
| Settings, recordings and books written by the versions before this one (up to 1.4.1, build 35.1) | simulator | `UpgradeTests` |
| Writing, reading, library, undo, draft, paste, edge swipe | iPhone 15 Pro Max, iPhone SE | `SpeechUITests` |
| Apple's accessibility audit on every screen, touch targets, largest text | iPhone 15 Pro Max, iPhone SE, iPad | `AccessibilityUITests`, `DynamicTypeLayoutUITests` |
| Pictures for a design review (by hand) | any simulator | `DesignScreenshotTests` |

Apple's Dynamic Type audit reports ordinary text as "unsupported" when the rows above it grow and push it off the screen while the audit
measures (`AuditProbeUITests.testNoteBelowRowsThatGrow…` shows it with plain rows). `auditWholeScreen` does not ignore such a finding: it starts
the app at the largest text size and measures the same element, which has to have grown by at least 1.4 times.

iOS 26 simulators do not list the voices of speech extensions, so `SpeechProviderTests` and `SystemSpeechPathTests` are skipped there with that
reason. How iOS itself hosts the extension can only be seen on an iPhone.

Lockdown Mode is simulated with WebKit's own switch (`isLockdownModeEnabled = true`), which removes WebAssembly from the web view as on a
locked-down phone. That is not the same as a phone in Lockdown Mode.

Only an iPhone can show: Lockdown Mode as a whole, audio with the screen locked for a long time, calls and headphones, listening quality,
memory, heat and battery, VoiceOver with the system voices. See [the checklist](SYSTEM-SPEECH-DEVICE-TESTING.tr.md).

## 1.3.0 native engine and speech provider

Automated (workflow `native-speech-provider.yml`):
* `python3 scripts/check-repository.py` (identifiers, versions, extension contract, forbidden tokens, provenance pins).
* Rust: `cargo test --locked` and `node tests/test-normalizer-parity.mjs` (449/449 WASM vs native).
* Linux Swift package tests with real ONNX models (stream, cancellation, SSML, symbols, snapshot, parity against the recorded Studio reference): 20 XCTests.
* iOS Simulator build with the extension embedded; unsigned device IPA built and verified by `scripts/verify-ipa.py` (extension present, model hashes, versions, no signing material).

Not automated or not run: simulator Audio Unit discovery tests, accessibility UI tests, benchmarks on devices, and everything that needs a physical iPhone with VoiceOver (BLOCKED, see `docs/SYSTEM-SPEECH-DEVICE-TESTING.tr.md`).

