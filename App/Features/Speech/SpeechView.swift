// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import SpeechCore

@MainActor
struct SpeechView: View {
    @ObservedObject var model: SpeechViewModel
    @ObservedObject var library: RecordingStore
    @ObservedObject var settings: AppSettings
    @ObservedObject var playback: RecordingPlayback
    @ObservedObject var exporter: ExportCoordinator
    @FocusState private var editing: Bool
    @State private var confirmClear = false
    @State private var showBook = false
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .title3) private var logoSize: CGFloat = 54
    @ScaledMetric(relativeTo: .body) private var readHeight: CGFloat = 52
    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    AdaptiveStack(horizontalAlignment: .leading, spacing: 14, verticalSpacing: 10) {
                        // Large text sizes: the icon becomes a small top row and the text gets the full width.
                        BrandLogo(size: typeSize.isAccessibilitySize ? 40 : 54)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("EMA LIGHTNING").font(.caption.weight(.bold)).tracking(2).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Text("Kelimelerin, ses bulsun.").font(.title3.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.top, 6).accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
                    editor
                    if let message = model.errorMessage { errorCard(message) }
                    if settings.developerMode {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("GELİŞTİRİCİ").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                            DiagnosticsPanel(diagnostics: model.diagnostics)
                        }.padding(18).background(StudioStyle.card, in: RoundedRectangle(cornerRadius: 24))
                    }
                    audiobookCard
                    recent
                    AdaptiveStack(horizontalAlignment: .center, spacing: 6, verticalSpacing: 6) {
                        Image(systemName: "lock.shield")
                        Text("Cihazında oluşturulur. Sana ait kalır.").multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                    }.font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.bottom, 12)
                        .accessibilityElement(children: .combine)
                }.padding(.horizontal, 20)
            }.scrollDismissesKeyboard(.interactively).background(StudioStyle.background).navigationTitle("Oluştur")
                .toolbar { ToolbarItem(placement: .topBarTrailing) { if editing { Button("Bitti") { editing = false } } } }
                .navigationDestination(for: SpeechRecording.self) { recording in
                    RecordingDetailView(recordingID: recording.id, library: library, playback: playback, exporter: exporter, model: model)
                }
                .sheet(isPresented: $showBook) {
                    AudiobookView(model: model, playback: playback).environmentObject(LibraryHolder(library))
                }
                .onChange(of: model.finishedRecording?.id) { _ in
                    guard let recording = model.finishedRecording else { return }
                    do { try playback.play(recording, url: library.url(for: recording)) } catch { model.reportPlaybackFailure(error) }
                }
                .confirmationDialog("Metin temizlensin mi?", isPresented: $confirmClear, titleVisibility: .visible) {
                    Button("Metni temizle", role: .destructive) { model.text = "" }
                }
        }
    }
    private var engineTitle: String {
        switch model.choice {
        case .ema: return "EMA sesi"
        case .system: return "Apple önizlemesi"
        case .alternative:
            return VoicePack.displayName(forVoice: model.alternativeVoiceID)
        }
    }
    private var editor: some View {
        VStack(alignment: .leading, spacing: 16) {
            // At accessibility sizes the title and the badge are stacked (title gets the full width, the badge sits on its own
            // line below it); the badge is one unbreakable word and never shares a narrow column with the title.
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .firstTextBaseline, spacing: 8, verticalSpacing: 10) {
                Label(engineTitle, systemImage: "waveform").font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true).layoutPriority(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                if model.choice != .system {
                    Text("ÇEVRİMDIŞI").font(.caption2.weight(.bold)).tracking(1).foregroundStyle(StudioStyle.accent)
                        .fixedSize()
                        .padding(.horizontal, 8).padding(.vertical, 5).background(StudioStyle.accent.opacity(0.08), in: Capsule())
                        .accessibilityLabel("Çevrimdışı çalışır")
                }
            }
            ZStack(alignment: .topLeading) {
                if model.text.isEmpty {
                    Text("Bir mesaj, bir hikâye, bir fikir…\nSeslendirmek istediğin metni yaz.")
                        .foregroundStyle(.tertiary).padding(.top, 8).padding(.leading, 5).allowsHitTesting(false).accessibilityHidden(true)
                }
                TextEditor(text: $model.text).scrollContentBackground(.hidden).frame(minHeight: 160, maxHeight: 240)
                    .font(.body).focused($editing).accessibilityLabel("Okunacak metin").accessibilityHint("Uzun metinler otomatik olarak bölümlere ayrılır").accessibilityIdentifier("speechInput")
            }
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .center, spacing: 8, verticalSpacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(model.text.count) karakter").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityLabel("Karakter sayısı").accessibilityValue("\(model.text.count)")
                    if model.text.count > SpeechRequest.maximumLength {
                        Text("Uzun metin, arka planda otomatik bölümlere ayrılıp tek kayıtta birleştirilecek.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("longTextNotice")
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Menu {
                    Button("Örnek metin", systemImage: "text.quote") { model.text = SpeechViewModel.exampleText }
                    Button("Uzun metin / sesli kitap…", systemImage: "books.vertical") { showBook = true }
                    Button("Metni temizle", systemImage: "trash", role: .destructive) { confirmClear = true }
                } label: { Image(systemName: "ellipsis.circle").font(.title3).foregroundStyle(.secondary).frame(minWidth: 44, minHeight: 44) }
                    .disabled(model.isGenerating).accessibilityLabel("Metin seçenekleri")
            }
            Button { editing = false; playback.stop(); model.speak() } label: {
                HStack(spacing: 10) {
                    if model.isGenerating { ProgressView().tint(.white) } else { Image(systemName: "play.fill") }
                    Text(model.isGenerating ? "Ses oluşturuluyor" : "Oku").fontWeight(.semibold).fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 6).frame(maxWidth: .infinity, minHeight: readHeight)
            }.buttonStyle(.plain).foregroundStyle(.white).background(StudioStyle.accent, in: RoundedRectangle(cornerRadius: 16))
                .opacity(model.isGenerating ? 0.7 : 1).disabled(model.isGenerating || exporter.isExporting)
                .accessibilityHint(model.choice == .system ? "Metni Apple önizleme sesiyle okur" : "Metni çevrimdışı \(engineTitle) ile okur ve kaydeder")
                .accessibilityIdentifier("readButton")
            ReadStatus(diagnostics: model.diagnostics, working: model.isGenerating, developer: settings.developerMode, progress: model.progressText, stop: model.stop)
            if model.choice == .system {
                Text("Apple sesi yalnızca önizleme içindir. Kayıt ve paylaşım için EMA sesini seç.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.padding(20).background(StudioStyle.card, in: RoundedRectangle(cornerRadius: 26))
    }
    private func errorCard(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Ses oluşturulamadı", systemImage: "exclamationmark.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                .accessibilityAddTraits(.isHeader)
            Text(settings.developerMode ? message : "İşlem tamamlanamadı. Yeniden deneyebilirsin. Ayrıntılar için Ayarlar’dan Geliştirici Modu’nu aç.")
                .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled).accessibilityIdentifier("engineError")
        }.padding(18).frame(maxWidth: .infinity, alignment: .leading).background(StudioStyle.card, in: RoundedRectangle(cornerRadius: 20))
    }
    private var audiobookCard: some View {
        Button { showBook = true } label: {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 14, verticalSpacing: 10) {
                Image(systemName: "books.vertical").font(.title3).foregroundStyle(StudioStyle.accent)
                    .frame(minWidth: 46, minHeight: 46).background(StudioStyle.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 14)).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Uzun metin / sesli kitap").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                    Text("TXT, EPUB, PDF içe aktar; bölümlere ayır").font(.caption).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(StudioStyle.card, in: RoundedRectangle(cornerRadius: 22))
                .contentShape(RoundedRectangle(cornerRadius: 22))
        }.buttonStyle(.plain).disabled(model.isGenerating)
            .accessibilityElement(children: .combine).accessibilityHint("Uzun metinleri ve kitapları bölümlere ayırarak seslendirir")
            .accessibilityIdentifier("audiobookEntry")
    }
    private var recent: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveStack(horizontalAlignment: .leading, verticalAlignment: .firstTextBaseline, spacing: 8, verticalSpacing: 4) {
                Text("Son kayıtların").font(.title3.weight(.bold)).accessibilityAddTraits(.isHeader)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                Text("\(library.recordings.count) kayıt").font(.caption).foregroundStyle(.secondary)
            }
            if library.recordings.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Image(systemName: "tray").font(.title2).foregroundStyle(.tertiary).accessibilityHidden(true)
                    Text("İlk sesin burada seni bekleyecek.").font(.subheadline.weight(.medium))
                    Text("EMA ile oluşturduğun sesler otomatik kaydedilir.").font(.caption).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true).padding(20).frame(maxWidth: .infinity, alignment: .leading).background(StudioStyle.card, in: RoundedRectangle(cornerRadius: 22))
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(library.recordings.prefix(3).enumerated()), id: \.element.id) { index, recording in
                        if index > 0 { Divider().padding(.leading, typeSize.isAccessibilitySize ? 0 : 60) }
                        NavigationLink(value: recording) { RecordingRow(recording: recording) }.buttonStyle(.plain)
                    }
                }.padding(.horizontal, 16).padding(.vertical, 6).background(StudioStyle.card, in: RoundedRectangle(cornerRadius: 22))
            }
        }
    }
}
@MainActor
private struct ReadStatus: View {
    @ObservedObject var diagnostics: EMADiagnostics
    let working: Bool
    let developer: Bool
    let progress: String?
    let stop: () -> Void
    var body: some View {
        if diagnostics.tapAcknowledged {
            AdaptiveStack(horizontalAlignment: .leading, spacing: 8, verticalSpacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Oku butonuna basıldı").accessibilityIdentifier("tapAcknowledgement")
                    if working {
                        Text(progress.map { "Uzun metin hazırlanıyor · \($0)" } ?? (developer ? diagnostics.currentStage?.title ?? "İstek hazırlanıyor…" : "Sesin hazırlanıyor…"))
                            .accessibilityIdentifier("liveStage").accessibilityAddTraits(.updatesFrequently)
                    }
                }.font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if working {
                    Button("Durdur", systemImage: "stop.fill", action: stop).font(.caption.weight(.semibold)).buttonStyle(.bordered).accessibilityIdentifier("stopButton")
                }
            }
        }
    }
}
