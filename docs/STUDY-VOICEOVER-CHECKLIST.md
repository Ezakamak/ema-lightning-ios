# EkaTech Study — VoiceOver checklist (separate repository)

Requested in user feedback (Feedback A). This is **work for `ekatech-study-ios`**, not this repository; nothing there was changed.
Use as an acceptance checklist; replace "pass" only after testing with VoiceOver on a device.

1. Every control has a meaningful `accessibilityLabel`; icon-only buttons are labelled; decorative images are hidden.
2. State is exposed as value/traits (selected, disabled, expanded), not only by colour.
3. Reading order matches visual order; custom layouts use `accessibilitySortPriority`/containers deliberately.
4. Question/answer or flashcard flows: announce the new content when it changes (`UIAccessibility.post(.screenChanged/.layoutChanged)`); no focus loss after submitting.
5. Timers, progress and results are announced (`.announcement`) and available as text.
6. Gestures (swipe, drag, long-press) have accessible alternatives (`accessibilityAction`).
7. Dynamic Type up to accessibility sizes without truncated/clipped controls; Bold Text, Reduce Motion and Increase Contrast honoured.
8. Touch targets ≥ 44×44 pt; headings marked with `.isHeader` for rotor navigation.
9. Modal sheets/alerts trap focus correctly and return it to the invoking control on dismiss.
10. Run Xcode's Accessibility Inspector and `performAccessibilityAudit()` in UI tests; then a manual VoiceOver pass (Turkish voice) over onboarding, main study loop, settings.
