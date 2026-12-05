# Releases

1. Merge reviewed changes to main after the iOS workflow passes. Confirm that the release accurately describes the current engine. Update the changelog and release notes through a PR.
2. Smoke-test on a physical iPhone: Turkish text, empty/long input, stop, background/foreground and voice-unavailable handling. Recheck the license inventory and any new binary/model provenance.
3. Tag the reviewed main commit with a new `vMAJOR.MINOR.PATCH`, for example `git tag -a v0.1.0 -m 'Release 0.1.0'` followed by `git push origin v0.1.0`. Never move a published tag.
4. CI checks packaging/provenance and creates an arm64 unsigned archive/IPA in the build job. Full domain and simulator tests are optional via workflow_dispatch → run_tests; record whether they were run or skipped. A release job verifies that the tag commit is contained in main, verifies SHA256SUMS, then creates a **draft** Release containing the IPA, checksums and license bundle. The build must pass. Optional simulator results must be reported accurately and are not implied by a green build. A downloadable PR artifact alone is not proof that iOS inference passed.
5. Review the draft, add changelog highlights and device test results, and publish it in GitHub Releases. Drafts are not publicly downloadable; Actions artifacts expire after 30 days. Published release assets remain available according to repository retention/access.

No signing secrets are needed. Release/preview delivery jobs alone get contents:write. The workflow does not merge PRs or publish drafts automatically. Re-running an already-created tag release fails rather than replacing assets; inspect and manage the existing draft explicitly, or use a new version if code changed.

For manual Actions runs use main or a review branch; manual runs build artifacts and prepare a draft preview; run_tests defaults off. A preview must state the remaining physical-device validation gaps in docs/TESTING.md. Do not publish a stable/device-verified release until airplane-mode cold launch, audible EMA output and device resource checks pass.

Code-only follow-up commits may use `[skip ci]` at the maintainer's request. Such commits have no new verified IPA; do not present a previous build as containing their changes.

## 1.3.0 checklist

1. Green `native-speech-provider.yml` and `ios.yml` on the release commit.
2. Compare IPA sizes in the run artifacts (the extension adds a second copy of the models).
3. Perform the physical-device plan in `docs/SYSTEM-SPEECH-DEVICE-TESTING.tr.md`; do not claim voice quality or VoiceOver behavior without it.
4. Upload via the TestFlight workflow with version 1.3.0.

