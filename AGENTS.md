# Maintainer workflow preferences

## CI policy (this repository is public)

- No check starts by itself: the owner turned the push and pull request triggers off on 2026-12-31. Only a `v*`
  tag still builds a release. Do not add automatic triggers back.
- The repository is public, so GitHub Actions minutes are not a constraint here. Start the relevant workflows by hand
  (`native-speech-provider.yml`, `ios.yml`, `pronunciation.yml`) for changes that touch native code, the Xcode
  project, models or release packaging, and read the logs before declaring a fix.
- Never use `[skip ci]`, never weaken, delete or skip a test to get green, and diagnose a failure before
  re-running. Report honestly which checks ran and which could not (for example physical-device and
  VoiceOver checks are BLOCKED without a device).
- Do not claim device validation that did not happen.
- Signing secrets (`ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_PRIVATE_KEY`, `APPLE_TEAM_ID`) are never printed, copied
  or modified. The bundle identifier `net.ekatech.ema-lightning-ios.627Y9N4Q6P` must not change. Nothing is
  released to the App Store automatically.

## Technical rules

- Keep the real offline EMA engine, original notices and licenses, and the user's original
  display/history/caption text. Pronunciation hints affect synthesis only.
- Keep the WASM Studio engine and its features. The native engine (`Packages/EMANativeCore`) serves the system
  speech provider and must stay in parity with it (`tests/test-normalizer-parity.mjs`, reference fixtures).
- The speech provider extension and native core must stay offline, UI-free and must never log or store raw
  request text. The render path must not lock or allocate.
- Keep an attached, visible WebKit viewport; it is the wave in the control strip
  at the bottom of every page (`App/Features/Dock/Dock.swift`). Do not remove the
  host, rebuild it while navigating or hide it in a 1×1 background when editing UI.
- The native engine also speaks in the app when WebAssembly is missing (Lockdown
  Mode), when the web engine fails and when the app is off the screen. Where
  WebAssembly works, the web engine stays the default. Tests of the web path must
  assert `lastBackend == .webAssembly`, or the fallback hides a failure.
- Do not weaken `scripts/check-repository.py` or `scripts/verify-ipa.py`.

## Commit attribution

- Author and commit as `Emir Aksu <116961300+Ezakamak@users.noreply.github.com>`, also in cloud sessions.
  Set both author and committer before committing.
- Do not add `Co-Authored-By`, `Claude-Session` or "Generated with" lines to commits or pull requests.
