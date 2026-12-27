// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import SpeechCore

@MainActor
struct PronunciationDictionaryView: View {
    @ObservedObject var store: PronunciationStore
    @ObservedObject private var sync: PronunciationSyncService
    init(store: PronunciationStore) { self.store = store; self.sync = store.sync }
    @State private var selection = 0
    @State private var search = ""
    @State private var editor: DictionaryEditorItem?
    @State private var deleting: PersonalPronunciation?
    @State private var error: String?
    private func matches(_ rule: PronunciationRule) -> Bool {
        search.isEmpty || rule.word.localizedCaseInsensitiveContains(search) || rule.pronunciation.localizedCaseInsensitiveContains(search)
    }
    var body: some View {
        List {
            Section {
                Picker("Sözlük", selection: $selection) {
                    Text("Senin (\(store.personal.count))").tag(0)
                    Text("Hazır (\(store.availableRules.count))").tag(1)
                }.pickerStyle(.segmented)
            }.listRowSeparator(.hidden)
            if let loadError = store.loadError { Section { Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.warning) } }
            if selection == 0 {
                personalSection
            } else {
                ForEach(Array(Set(store.availableRules.map(\.category))).sorted(), id: \.self) { category in
                    let entries = store.availableRules.filter { $0.category == category && matches($0) }.sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
                    if !entries.isEmpty {
                        Section {
                            ForEach(entries) { rule in
                                let custom = store.personalOverride(for: rule)
                                Button { editor = DictionaryEditorItem(rule: custom?.rule ?? rule, personalID: custom?.id, enabled: custom?.enabled ?? true) } label: {
                                    row(custom?.rule ?? rule, enabled: custom?.enabled ?? true, badge: custom == nil ? nil : "Senin okunuşun")
                                }.buttonStyle(.plain)
                            }
                        } header: { SectionTitle(category) }
                    }
                }
            }
            Section {
                Toggle("Hazır listeyi kullan", isOn: $store.useBuiltIns).tint(Palette.success)
                    .accessibilityIdentifier("useBuiltInPronunciations")
            } footer: { SectionNote("Senin eklediğin okunuş her zaman önce gelir. Değişiklik bir sonraki okumada geçerli olur; metnin ve eski kayıtların değişmez.") }
            PronunciationSyncSection(sync: store.sync)
        }.pageList().dockInset().navigationTitle("Telaffuz sözlüğü").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Kelime veya okunuş ara")
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button("Kelime ekle", systemImage: "plus") { add() }.accessibilityIdentifier("addPronunciation")
            } }
            .sheet(item: $editor) { PronunciationEditor(store: store, item: $0) }
            .confirmationDialog("“\(deleting?.rule.word ?? "")” silinsin mi?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
                Button("Sil", role: .destructive) {
                    guard let deleting else { return }
                    do { try store.remove(deleting); self.deleting = nil } catch { self.error = error.localizedDescription }
                }
            } message: { Text("Hazır listede aynı kelime varsa onun okunuşu yeniden geçerli olur.") }
            .alert("Sözlük kaydedilemedi", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("Tamam", role: .cancel) { error = nil }
            } message: { Text(error ?? "") }
    }
    private func add() { editor = DictionaryEditorItem(rule: PronunciationRule(word: "", pronunciation: ""), personalID: nil, enabled: true) }
    private var personalSection: some View {
        Section {
            let entries = store.personal.filter { matches($0.rule) }.sorted { $0.rule.word.localizedStandardCompare($1.rule.word) == .orderedAscending }
            if entries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.personal.isEmpty ? "Yanlış okunan bir kelime mi var?" : "Sonuç yok").font(.headline)
                    Text("Nasıl okunacağını sen yaz. Örnek: iPhone, Ayfon.").font(.subheadline).foregroundStyle(Palette.secondary)
                    if store.personal.isEmpty { Button("Kelime ekle") { add() }.buttonStyle(TileButtonStyle()).padding(.top, 4) }
                }.padding(.vertical, 8)
            }
            ForEach(entries) { entry in
                Button { editor = DictionaryEditorItem(rule: entry.rule, personalID: entry.id, enabled: entry.enabled) } label: {
                    row(entry.rule, enabled: entry.enabled, badge: nil)
                }.buttonStyle(.plain)
                    .swipeActions { Button("Sil", role: .destructive) { deleting = entry } }
                    .accessibilityHint("Okunuşu düzenler")
            }
        }
    }
    private func row(_ rule: PronunciationRule, enabled: Bool, badge: String?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .firstTextBaseline, spacing: 8, verticalSpacing: 3) {
                Text(rule.word).font(.body.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !enabled { Text("Kapalı").font(.footnote).foregroundStyle(Palette.secondary) }
                else if let badge { Text(badge).font(.footnote).foregroundStyle(Palette.secondary) }
            }
            Text(rule.pronunciation).font(.subheadline).foregroundStyle(Palette.secondary)
        }.padding(.vertical, 4).contentShape(Rectangle())
            .accessibilityElement(children: .ignore).accessibilityLabel(rule.word)
            .accessibilityValue("okunuşu \(rule.pronunciation)\(enabled ? "" : ", kapalı")")
    }
}

private struct DictionaryEditorItem: Identifiable {
    let id = UUID()
    let rule: PronunciationRule
    let personalID: UUID?
    let enabled: Bool
}

@MainActor
private struct PronunciationEditor: View {
    @ObservedObject var store: PronunciationStore
    let item: DictionaryEditorItem
    @Environment(\.dismiss) private var dismiss
    @State private var word: String
    @State private var pronunciation: String
    @State private var enabled: Bool
    @State private var error: String?
    init(store: PronunciationStore, item: DictionaryEditorItem) {
        self.store = store; self.item = item
        _word = State(initialValue: item.rule.word)
        _pronunciation = State(initialValue: item.rule.pronunciation)
        _enabled = State(initialValue: item.enabled)
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    TextField("Örnek: iPhone", text: $word).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("pronunciationWord")
                } header: { SectionTitle("Metinde böyle yazıyor") }
                Section {
                    TextField("Örnek: Ayfon", text: $pronunciation).autocorrectionDisabled()
                        .accessibilityIdentifier("pronunciationReading")
                } header: { SectionTitle("Böyle oku") }
                Section {
                    Toggle("Bu okunuşu kullan", isOn: $enabled).tint(Palette.success)
                } footer: { SectionNote("Yalnızca tam kelimeler ve ifadeler eşleşir. Kapatırsan kelime yazıldığı gibi okunur. Sözlüğün yalnızca bu cihazda durur.") }
                if let error { Section { Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Palette.warning) } }
            }.pageList().navigationTitle("Okunuş").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Vazgeç") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Kaydet") {
                            do { try store.save(word: word, pronunciation: pronunciation, enabled: enabled, replacingID: item.personalID); dismiss() }
                            catch { self.error = error.localizedDescription }
                        }.accessibilityIdentifier("savePronunciation")
                    }
                }
        }
    }
}

@MainActor
private struct PronunciationSyncSection: View {
    @ObservedObject var sync: PronunciationSyncService
    var body: some View {
        Section {
            LabeledContent("Sürüm", value: sync.dictionary.map { String($0.version) } ?? "Uygulamayla gelen")
            if let dictionary = sync.dictionary { LabeledContent("Kelime sayısı", value: String(dictionary.ruleCount)) }
            if let date = sync.lastSuccess { LabeledContent("Son kontrol") { Text(date, style: .date) } }
            Text(sync.message).font(.footnote).foregroundStyle(Palette.secondary)
            Button { Task { await sync.check(force: true) } } label: {
                AdaptiveStack(horizontalAlignment: .leading, spacing: 8, verticalSpacing: 6) { Text("Güncellemeleri kontrol et").fixedSize(horizontal: false, vertical: true); if sync.checking { ProgressView() } }
            }.disabled(sync.checking)
            Text("Yalnızca liste indirilir. Metinlerin ve kendi sözlüğün gönderilmez.")
                .font(.footnote).foregroundStyle(Palette.secondary)
        } header: { SectionTitle("Hazır liste") }
    }
}
