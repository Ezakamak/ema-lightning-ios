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
            PageSection {
                Picker("Sözlük", selection: $selection) {
                    Text("Eklediklerin (\(store.personal.count))").tag(0)
                    Text("Hazır liste (\(store.availableRules.count))").tag(1)
                }.pickerStyle(.segmented)
            }.listRowSeparator(.hidden)
            if let loadError = store.loadError { PageSection { Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.warning) } }
            if selection == 0 {
                personalSection
            } else {
                PageSection(note: "Uygulamalar, markalar ve kısaltmalar için hazır okunuşlar.") {
                    Toggle("Hazır listeyi kullan", isOn: $store.useBuiltIns).tint(Palette.success)
                        .accessibilityIdentifier("useBuiltInPronunciations")
                }
                PronunciationSyncSection(sync: store.sync)
                ForEach(Array(Set(store.availableRules.map(\.category))).sorted(), id: \.self) { category in
                    let entries = store.availableRules.filter { $0.category == category && matches($0) }.sorted { $0.word.localizedStandardCompare($1.word) == .orderedAscending }
                    if !entries.isEmpty {
                        PageSection(category) {
                            ForEach(entries) { rule in
                                let custom = store.personalOverride(for: rule)
                                Button { editor = DictionaryEditorItem(rule: custom?.rule ?? rule, personalID: custom?.id, enabled: custom?.enabled ?? true) } label: {
                                    row(custom?.rule ?? rule, enabled: custom?.enabled ?? true, badge: custom == nil ? nil : "Senin okunuşun")
                                }.buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
        }.pageList().dockInset().navigationTitle("Telaffuz sözlüğü").navigationBarTitleDisplayMode(.inline)
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Kelime ya da okunuş ara")
            .toolbar { ToolbarItem(placement: .topBarTrailing) {
                Button("Kelime ekle", systemImage: "plus") { add() }.accessibilityIdentifier("addPronunciation")
            } }
            .sheet(item: $editor) { PronunciationEditor(store: store, item: $0).paperSheet() }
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
        PageSection(note: "Senin okunuşun hazır listeden önce gelir. Bir sonraki okumada geçerli olur; metnin ve eski kayıtların değişmez.") {
            let entries = store.personal.filter { matches($0.rule) }.sorted { $0.rule.word.localizedStandardCompare($1.rule.word) == .orderedAscending }
            if entries.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text(store.personal.isEmpty ? "Yanlış okunan bir kelime mi var?" : "Sonuç yok").font(.headline)
                    Text("Nasıl okunacağını sen yaz: “iPhone” yerine “ayfon” gibi.").font(.subheadline).foregroundStyle(Palette.secondary)
                    if store.personal.isEmpty { Button("Kelime ekle") { add() }.buttonStyle(TileButtonStyle()).padding(.top, 4) }
                }.padding(.vertical, 8)
            }
            ForEach(entries) { entry in
                Button { editor = DictionaryEditorItem(rule: entry.rule, personalID: entry.id, enabled: entry.enabled) } label: {
                    row(entry.rule, enabled: entry.enabled, badge: nil)
                }.buttonStyle(.plain)
                    .swipeActions { Button("Sil", systemImage: "trash") { deleting = entry }.tint(.red) }
                    .accessibilityAction(named: "Sil") { deleting = entry }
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
                PageSection("Metinde böyle yazıyor") {
                    TextField("Örnek: iPhone", text: $word).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .accessibilityIdentifier("pronunciationWord")
                }
                PageSection("Böyle oku") {
                    TextField("Örnek: ayfon", text: $pronunciation).autocorrectionDisabled()
                        .accessibilityIdentifier("pronunciationReading")
                }
                PageSection(note: "Ekli hâlleri de tanınır: iPhone’u, iPhone’dan. Başka bir kelimenin içindeyse uygulanmaz. Kapatırsan kelime yazıldığı gibi okunur. Sözlüğün yalnızca bu cihazda durur.") {
                    Toggle("Bu okunuşu kullan", isOn: $enabled).tint(Palette.success)
                }
                if let error { PageSection { Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(Palette.warning) } }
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
        PageSection(note: "Yalnızca liste indirilir. Metinlerin ve kendi sözlüğün gönderilmez.") {
            Button { Task { await sync.check(force: true) } } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Güncellemeleri kontrol et").foregroundStyle(Color.primary)
                        Text(state).font(.footnote).foregroundStyle(Palette.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    if sync.checking { ProgressView() } else { Image(systemName: "arrow.clockwise").font(.footnote.weight(.semibold)).foregroundStyle(Palette.secondary).accessibilityHidden(true) }
                }
                .padding(.vertical, 6).contentShape(Rectangle())
            }
            .disabled(sync.checking).accessibilityElement(children: .combine).accessibilityIdentifier("checkDictionary")
        }
    }
    private var state: String {
        var parts = [sync.message]
        if let dictionary = sync.dictionary { parts.append("Sürüm \(dictionary.version).") }
        if let date = sync.lastSuccess { parts.append("Son kontrol: \(date.formatted(date: .long, time: .omitted)).") }
        return parts.joined(separator: " ")
    }
}
