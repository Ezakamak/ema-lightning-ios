# System voice: "EMA Lightning – Türkçe" (1.3.0)

EMA Lightning ships an Apple **Speech Synthesis Provider** audio-unit extension (`ausp`, `com.apple.AudioUnit`) that exposes one offline Turkish voice (`tr-TR`, identifier `net.ekatech.ema-lightning-ios.voice.tr-TR.ema`). It runs the native engine in the extension process, so it works when the app is not running.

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

## Maintainer requirements
Register App Group `group.net.ekatech.ema-lightning-ios.627Y9N4Q6P` and an App ID/profile for `net.ekatech.ema-lightning-ios.627Y9N4Q6P.speechprovider` with that group. See `TESTFLIGHT.md`.

## Validation status
Linux/macOS automated tests only. Physical-device and VoiceOver validation: **BLOCKED / NOT RUN** (see `SYSTEM-SPEECH-DEVICE-TESTING.tr.md`).
