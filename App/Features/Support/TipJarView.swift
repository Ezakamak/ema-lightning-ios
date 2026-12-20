// SPDX-License-Identifier: Apache-2.0
import SwiftUI
import StoreKit

/// Opened only from the last row of Settings. Compact list, the app's own colours and radii, Apple's purchase sheet.
@MainActor
struct TipJarView: View {
    @ObservedObject var store: TipJarStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.purchase) private var purchase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("EMA Lightning herkes için ücretsiz ve reklamsız kalır. Bu bahşişler tamamen isteğe bağlıdır; hiçbir özelliği açmaz, ayrıcalık ya da abonelik sağlamaz. Her bahşiş tek seferlik bir ödemedir ve Apple üzerinden alınır.")
                        .font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("tipIntro")
                }
                if let notice = store.notice {
                    Section { NoticeRow(notice: notice) }
                }
                Section {
                    ForEach(TipTier.all) { tier in
                        TipRow(tier: tier, product: store.product(for: tier), loadState: store.loadState,
                               purchasingID: store.purchasingID, canPay: store.canMakePayments) { product in
                            Task { await store.purchase(product) { try await purchase($0) } }
                        }
                    }
                }
                // Status lives in ordinary rows, not in a section footer: Apple's Dynamic Type audit flags footer text as
                // "partially unsupported" in this list (CI, iPhone and iPad), while row text passes.
                if store.loadState != .loaded || !store.canMakePayments {
                    Section { status }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden).background(StudioStyle.background)
            .navigationTitle("Destek ol").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kapat") { dismiss() }.accessibilityIdentifier("tipClose")
                }
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: store.notice)
        }
        .tint(StudioStyle.accent)
        .interactiveDismissDisabled(store.purchasingID != nil)
        .task {
            store.isPresented = true
            store.clearNotice()
            await store.loadProducts()
            await store.finishUnfinishedTips()
        }
        .onDisappear { store.isPresented = false }
        .onChange(of: store.notice) { _, notice in
            if let notice { AccessibilityNotification.Announcement(NoticeRow.text(for: notice)).post() }
        }
    }

    @ViewBuilder private var status: some View {
        switch store.loadState {
        case .idle, .loading:
            HStack(spacing: 8) { ProgressView(); Text("Fiyatlar App Store’dan alınıyor…").font(.subheadline) }
                .accessibilityElement(children: .combine)
        case .failed(let failure):
            Text(failure == .offline
                 ? "İnternet bağlantısı yok gibi görünüyor. Destek seçenekleri bağlantı gelince yüklenir."
                 : "Destek seçenekleri şu an yüklenemedi.")
                .font(.subheadline).foregroundStyle(.secondary)
                .accessibilityIdentifier("tipLoadError")
            Button("Tekrar dene") { Task { await store.loadProducts() } }
                .accessibilityIdentifier("tipRetry")
        case .loaded:
            EmptyView()
        }
        if !store.canMakePayments {
            Text("Bu cihazda uygulama içi satın almalar kapalı.").font(.subheadline).foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct TipRow: View {
    let tier: TipTier
    let product: Product?
    let loadState: TipJarStore.LoadState
    let purchasingID: String?
    let canPay: Bool
    let buy: (Product) -> Void

    var body: some View {
        AdaptiveStack(horizontalAlignment: .leading, spacing: 12, verticalSpacing: 8) {
            Image(tier.imageName).resizable().scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(tier.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                Text(tier.description).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            action
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder private var action: some View {
        if let product {
            if purchasingID == product.id {
                ProgressView().frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel("\(tier.title): satın alma sürüyor")
            } else {
                Button(product.displayPrice) { buy(product) }
                    .font(.subheadline.weight(.semibold).monospacedDigit())
                    .buttonStyle(.bordered).buttonBorderShape(.capsule)
                    .disabled(purchasingID != nil || !canPay)
                    .accessibilityLabel("\(tier.title), \(product.displayPrice)")
                    .accessibilityHint("Apple’ın satın alma onay ekranını açar. Tek seferlik, isteğe bağlı bahşiş.")
                    .accessibilityIdentifier("tipBuy-\(tier.id)")
            }
        } else if loadState == .loaded {
            // Loaded, but App Store did not return this product: no price and no button rather than a fake one.
            Text("Şu an yok").font(.caption).foregroundStyle(.secondary)
        }
    }
}

@MainActor
private struct NoticeRow: View {
    let notice: TipJarStore.Notice
    var body: some View {
        Label {
            Text(Self.text(for: notice)).font(.subheadline).fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: icon).foregroundStyle(notice == .thanks ? StudioStyle.accent : .secondary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("tipNotice")
    }
    private var icon: String {
        switch notice {
        case .thanks: "heart.fill"
        case .pending: "clock"
        case .offline: "wifi.slash"
        case .notAllowed, .failed: "exclamationmark.circle"
        }
    }
    static func text(for notice: TipJarStore.Notice) -> String {
        switch notice {
        case .thanks: "Teşekkürler! Desteğin EMA Lightning’in gelişmesine güç veriyor."
        case .pending: "Satın alma onay bekliyor. Onaylanırsa işlem kendiliğinden tamamlanır."
        case .offline: "İnternet bağlantısı yok. Bağlantı gelince yeniden deneyebilirsin."
        case .notAllowed: "Bu hesapta veya cihazda uygulama içi satın alma kullanılamıyor."
        case .failed: "Satın alma tamamlanamadı. Daha sonra yeniden deneyebilirsin."
        }
    }
}
