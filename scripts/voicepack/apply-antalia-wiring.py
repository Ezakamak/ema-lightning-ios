#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Wires the optional Antalia-2 Mini voice pack into the files that belong to other work streams (engine, speech view model,
speech view, settings, audiobook label). Each edit is an exact find/replace with a single expected match; it is idempotent
(already applied -> skipped) and aborts without writing anything when an anchor is missing or ambiguous (the file moved on).

    python3 scripts/voicepack/apply-antalia-wiring.py [--root REPO] [--check]
"""
import argparse, sys
from pathlib import Path

EDITS = {
 "App/Infrastructure/EMASpeechEngine.swift": [
  ('var displayName: String { activeVoice == nil ? "EMA Lightning · ONNX / CPU" : "Enpe AI · \\(activeVoice ?? "") · ONNX / CPU" }',
   'var displayName: String { activeVoice == nil ? "EMA Lightning · ONNX / CPU" : "\\(VoicePack.displayName(forVoice: activeVoice ?? "")) · ONNX / CPU" }'),
  ('var engineLabel: String { activeVoice == nil ? "EMA Lightning (ONNX)" : "Enpe AI (ONNX) · \\(activeVoice ?? "")" }',
   'var engineLabel: String { activeVoice == nil ? "EMA Lightning (ONNX)" : "\\(VoicePack.pack(forVoice: activeVoice ?? "")?.engineName ?? "Enpe AI") (ONNX) · \\(activeVoice ?? "")" }'),
  # Core ML exists only for the Enpe models: every call site checks the pack of the selected voice.
  ('''        guard let pack = voiceDirectory?(voice) else { return nil }
        return nativeRenderer(pack: pack)''',
   '''        guard VoicePack.pack(forVoice: voice)?.supportsCoreML == true, let pack = voiceDirectory?(voice) else { return nil }
        return nativeRenderer(pack: pack)'''),
  ('if let selection, let native = nativeRenderer(pack: selection.directory) {',
   'if let selection, VoicePack.pack(forVoice: selection.voice)?.supportsCoreML == true, let native = nativeRenderer(pack: selection.directory) {', 2),
  ('''        if let directory = op.voiceDirectory {
            overlays[VoicePack.enpeTurbo6.serverDirectory] = .init(directory: directory, allowedFiles: VoicePack.enpeTurbo6.allowedFileNames)
        }''',
   '''        if let directory = op.voiceDirectory, let pack = VoicePack.pack(forVoice: op.voice ?? "") {
            overlays[pack.serverDirectory] = .init(directory: directory, allowedFiles: pack.allowedFileNames)
        }'''),
  ('guard VoicePack.enpeTurbo6.voices.contains(where: { $0.id == voice }) else {',
   'guard VoicePack.pack(forVoice: voice) != nil else {'),
  ('if let voice = op.voice { return "alt/enpe-worker.js?voice=\\(voice)" }',
   'if let voice = op.voice, let pack = VoicePack.pack(forVoice: voice) { return pack.workerFile(voice: voice) }'),
 ],
 "App/Features/Speech/SpeechViewModel.swift": [
  ('choice == .alternative && acceleration != .onnx && accelerationAvailable && voicePacks.isInstalled && ema.nativeSuspendedReason == nil',
   'choice == .alternative && acceleration != .onnx && accelerationAvailable && voicePacks.isInstalled && VoicePack.pack(forVoice: alternativeVoiceID)?.supportsCoreML == true && ema.nativeSuspendedReason == nil'),
  ('alternativeVoiceID = defaults.string(forKey: Self.voiceKey).flatMap { id in packs.pack.voices.contains { $0.id == id } ? id : nil } ?? packs.pack.voices[0].id\n        ema.voiceDirectory = { [weak packs] _ in packs?.installedDirectory }',
   'VoicePackCatalog.shared.adopt(packs)\n        alternativeVoiceID = defaults.string(forKey: Self.voiceKey).flatMap { id in VoicePack.pack(forVoice: id) != nil ? id : nil } ?? packs.pack.voices[0].id\n        ema.voiceDirectory = { VoicePackCatalog.shared.installedDirectory(forVoice: $0) }'),
  ('if defaults.string(forKey: Self.choiceKey) == "alternative", packs.isInstalled { choice = .alternative }',
   'if defaults.string(forKey: Self.choiceKey) == "alternative", VoicePackCatalog.shared.isInstalled(voice: alternativeVoiceID) { choice = .alternative }'),
  ('''        packObservation = packs.$state.sink { [weak self] state in
            guard let self, state != .installed, self.choice == .alternative else { return }
            self.choice = .ema
        }''',
   '''        packObservation = VoicePackCatalog.shared.stateChanges.sink { [weak self] change in
            guard let self, self.choice == .alternative, change.state != .installed,
                  change.packID == VoicePack.pack(forVoice: self.alternativeVoiceID)?.id else { return }
            self.choice = .ema
        }'''),
 ],
 "App/Features/Speech/SpeechView.swift": [
  ('''            let name = model.voicePacks.pack.voices.first { $0.id == model.alternativeVoiceID }?.title ?? model.alternativeVoiceID
            return "Enpe AI · \\(name)"''',
   '''            return VoicePack.displayName(forVoice: model.alternativeVoiceID)'''),
 ],
 "App/Features/Settings/SettingsView.swift": [
  ('    @ObservedObject private var packs: VoicePackStore\n',
   '    @ObservedObject private var packs: VoicePackStore\n    @ObservedObject private var catalog = VoicePackCatalog.shared\n'),
  ('if packs.isInstalled { Text("Enpe AI sesleri").tag(EngineChoice.alternative) }',
   'if catalog.anyInstalled || packs.isInstalled { Text("Alternatif sesler").tag(EngineChoice.alternative) }'),
  ('Eğitim verisi atıfları (CC BY 4.0) model kartındadır. Lisans metinleri Alternatif sesler ekranında.',
   'Eğitim verisi atıfları (CC BY 4.0) model kartındadır. Antalia-2 Mini (PatientDesk AI): Apache-2.0; metin ön yüzü verisi kısmen CMU Telaffuz Sözlüğü’nden türetilmiştir. Lisans metinleri Alternatif sesler ekranında.'),
 ],
 "App/Features/Audiobook/AudiobookJob.swift": [
  ('manifest.voice.map { "Enpe AI (ONNX) · \\($0)" }',
   'manifest.voice.map { "\\(VoicePack.pack(forVoice: $0)?.engineName ?? "Enpe AI") (ONNX) · \\($0)" }'),
 ],
}

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=str(Path(__file__).resolve().parents[2]))
    ap.add_argument("--check", action="store_true", help="only report")
    args = ap.parse_args()
    root = Path(args.root)
    pending, problems = {}, []
    for rel, edits in EDITS.items():
        text = (root / rel).read_text()
        for edit in edits:
            old, new = edit[0], edit[1]
            expected = edit[2] if len(edit) > 2 else 1
            if new in text and (old not in text or old == new):
                print(f"zaten uygulanmış  {rel}: {old[:60]!r}")
                continue
            n = text.count(old)
            if n != expected:
                problems.append(f"{rel}: {n} eşleşme (beklenen {expected}): {old[:80]!r}")
                continue
            text = text.replace(old, new)
            print(f"uygulanacak       {rel}: {old[:60]!r}")
        pending[rel] = text
    if problems:
        print("\n".join("HATA: " + p for p in problems)); sys.exit(1)
    if not args.check:
        for rel, text in pending.items(): (root / rel).write_text(text)
        print("Tamam: yazıldı.")

if __name__ == "__main__":
    main()
