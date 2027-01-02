# System voice: "EMA Lightning – Türkçe" (1.3.0)

EMA Lightning ships an Apple **Speech Synthesis Provider** audio-unit extension (`ausp`, `com.apple.AudioUnit`) that always exposes one offline Turkish voice (`tr-TR`, identifier `net.ekatech.ema-lightning-ios.voice.tr-TR.ema`) and, if the user switches it on, the downloaded Enpe (fast), Neo, Seda, Ahenk, Okur and Antalia voices (experimental, off by default; see `VOICEOVER-ALT-VOICES.tr.md`). It runs the native engine in the extension process, so it works when the app is not running.

## Using it
1. Install the app. 2. Settings > Accessibility > Spoken Content > Voices > Turkish > EMA Lightning, or Settings > Accessibility > VoiceOver > Speech > Voice. 3. In the app: Settings > "Sistem Sesi ve Erişilebilirlik" has availability status, guides and a listening test.

The app only reports what public APIs can observe (voice is installed/available). It never claims the voice is *selected* and uses no private URL schemes.

## Behavior
* SSML: safe XML parser (no DTD/entities); `say-as` (characters, digits), `sub`, `break`, `mark`, `phoneme` (text spoken, no phoneme synthesis), `p`/`s`.
* Symbols and punctuation have Turkish readings.
* Long text is sectioned (no truncation, no 1000-grapheme limit).
* Pitch is unsupported; volume/rate are supported.
* User pronunciation dictionary reaches the extension through an App Group snapshot (atomic, checksum-validated); without the App Group the bundled dictionary is used.
* No text is logged or stored.
* The newest request wins. A replaced or cancelled request stops at once and leaves neither audio nor markers to the next one.
* A long text starts with a short chunk, so the first sound does not wait for a whole sentence.
* A downloaded voice that is deleted, damaged, locked, too large for the memory left, or was in use when iOS ended the extension is replaced by EMA: never silence, never another downloaded voice.
* The extension keeps its crash guard and report in the first place that takes a record (`RecordStore`): App Group, its own folder, the shared keychain, its temporary folder. On an iPhone downloaded voices all sounded like EMA in 36.1; the likely cause, not yet confirmed on a phone, is that iOS lets a speech extension read the App Group but not write there (Apple forum thread 781915). The app also asks the audio unit itself for the report (`fullState`).
* `provider-diagnostics.json` holds numbers and states only: timings, memory, the voice used, why EMA stepped in, unexpected stops.

## Maintainer requirements
Register App Group `group.net.ekatech.ema-lightning-ios.627Y9N4Q6P` and an App ID/profile for `net.ekatech.ema-lightning-ios.627Y9N4Q6P.speechprovider` with that group. See `TESTFLIGHT.md`.

## Validation status
Linux automated tests, including a separate process killed with SIGKILL while it speaks. `ProviderAudioUnitTests` drive the audio unit in the simulator, in the app's process; they were written on Linux and have to be run on a Mac or in CI. iOS hosting the extension is not covered by any automated test on iOS 26 simulators. Physical-device and VoiceOver validation: **BLOCKED / NOT RUN** (see `SYSTEM-SPEECH-DEVICE-TESTING.tr.md`).

## Privacy
Text received by the voice is processed in memory only: it is never written to disk, logged, or sent over a network (the extension has no networking code; `scripts/check-repository.py` forbids `URLSession`, `Network` imports, `print`, `NSLog` and `os_log` in it). The App Group container holds the pronunciation dictionary snapshot, the catalog and files of downloaded voices, the crash marker of these voices and the text-free report. The extension has its own `PrivacyInfo.xcprivacy` (file timestamp API, reason C617.1, no tracking, no collected data). The ONNX Runtime binary is linked with `Network.framework` symbols from its CoreML code path; no network API is called.
