// SPDX-License-Identifier: Apache-2.0
import Foundation
import StoreKit

/// One of the three voluntary tips. Titles, descriptions and artwork are the ekatech-corporate support cards, unchanged.
/// A tip unlocks nothing: EMA Lightning stays free for everyone (App Store Review Guidelines 3.1.1, tipping).
struct TipTier: Identifiable, Equatable {
    let id: String
    let title: String
    let description: String
    let imageName: String

    static let all: [TipTier] = [
        TipTier(id: "com.ekatech.emalightning.tip.small",
                title: "Eka’ya Çay Ismarla",
                description: "Eka bugün de seninle ders çalışmaktan yoruldu. Bir çayı hak etti.",
                imageName: "SupportTipSmall"),
        TipTier(id: "com.ekatech.emalightning.tip.medium",
                title: "Eka’ya Ses Ver",
                description: "Eka’nın söyleyecek çok şeyi var. EMA Lightning’in gelişimine destek ol, Eka’nın sesi daha gür çıksın!",
                imageName: "SupportTipMedium"),
        TipTier(id: "com.ekatech.emalightning.tip.large",
                title: "Eka’nın Anılarını Ölümsüzleştir",
                description: "Eka’nın anıları Obsidian’ın derinliklerinde kaybolmasın. Album Gallery’ye destek ol, anılarına sahip çık!",
                imageName: "SupportTipLarge"),
    ]
    static var productIDs: [String] { all.map(\.id) }
}

/// StoreKit 2 tip jar. Products are requested only when the support sheet asks for them; nothing is loaded at launch.
/// The only launch-time work is the `Transaction.updates` listener (local, no request), which finishes tips that complete
/// outside the sheet (Ask to Buy approvals, interrupted purchases) so they are never left in the queue.
@MainActor
final class TipJarStore: ObservableObject {
    static let shared = TipJarStore()

    enum LoadState: Equatable { case idle, loading, loaded, failed(Failure) }
    enum Failure: Equatable { case offline, unavailable }
    /// What the sheet shows after a purchase attempt. A cancellation shows nothing.
    enum Notice: Equatable { case thanks, pending, offline, notAllowed, failed }

    typealias ProductLoader = ([String]) async throws -> [Product]
    typealias Purchaser = (Product) async throws -> Product.PurchaseResult

    @Published private(set) var products: [String: Product] = [:]
    @Published private(set) var loadState: LoadState = .idle
    /// Product being purchased; while set every tip button is disabled, so repeated taps and parallel purchases are impossible.
    @Published private(set) var purchasingID: String?
    @Published private(set) var notice: Notice?
    /// True while the sheet is on screen. A tip finished by the listener only thanks the user if they are looking at the sheet:
    /// the app never pops anything up on its own.
    var isPresented = false

    private let loader: ProductLoader
    /// The App Store sometimes does not answer at all. After this time the sheet says so and offers another try.
    private let patience: Duration
    private var attempt = 0
    private var updates: Task<Void, Never>?

    init(patience: Duration = .seconds(12), loader: @escaping ProductLoader = { try await Product.products(for: $0) }) {
        self.loader = loader; self.patience = patience
    }

    var canMakePayments: Bool { AppStore.canMakePayments }

    func startTransactionListener() {
        guard updates == nil else { return }
        updates = Task.detached(priority: .utility) { [weak self] in
            for await result in Transaction.updates {
                await self?.handleUpdate(result)
            }
        }
    }

    /// Local sweep (no request): finishes tip transactions that are still unfinished, e.g. after the app was killed mid-purchase.
    /// Called when the sheet opens, as a backstop to the listener.
    func finishUnfinishedTips() async {
        for await result in Transaction.unfinished {
            let transaction: Transaction
            switch result {
            case .verified(let t): transaction = t
            case .unverified(let t, _): transaction = t
            }
            if TipTier.productIDs.contains(transaction.productID) { await transaction.finish() }
        }
    }

    func product(for tier: TipTier) -> Product? { products[tier.id] }

    func loadProducts() async {
        if loadState == .loading { return }
        if loadState == .loaded, products.count == TipTier.all.count { return }
        loadState = .loading
        attempt += 1
        let current = attempt
        let limit = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard let self, !Task.isCancelled, self.attempt == current, self.loadState == .loading else { return }
            self.loadState = .failed(.unavailable)
        }
        defer { limit.cancel() }
        do {
            let loaded = try await loader(TipTier.productIDs)
            // A late answer is still an answer, unless there is something better already.
            guard current == attempt || products.isEmpty else { return }
            let known = Set(TipTier.productIDs)
            products = Dictionary(loaded.filter { known.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            loadState = products.isEmpty ? .failed(.unavailable) : .loaded
        } catch {
            guard current == attempt else { return }
            products = [:]
            loadState = .failed(Self.isOffline(error) ? .offline : .unavailable)
        }
    }

    /// `purchaser` is SwiftUI's `PurchaseAction` in the app (Apple's own confirmation sheet, bound to the window scene).
    func purchase(_ product: Product, using purchaser: Purchaser? = nil) async {
        guard purchasingID == nil else { return }
        purchasingID = product.id
        defer { purchasingID = nil }
        notice = nil
        do {
            let result: Product.PurchaseResult
            if let purchaser { result = try await purchaser(product) } else { result = try await product.purchase() }
            notice = await Self.handle(result)
        } catch {
            notice = Self.notice(for: error)
        }
    }

    func clearNotice() { notice = nil }

    // MARK: - Outcomes

    /// Finishes every transaction it receives, verified or not: a tip delivers no content, and an unfinished consumable
    /// would be redelivered on every launch.
    static func handle(_ result: Product.PurchaseResult) async -> Notice? {
        switch result {
        case .success(let verification):
            switch verification {
            case .verified(let transaction):
                await transaction.finish()
                return .thanks
            case .unverified(let transaction, _):
                await transaction.finish()
                return .failed
            }
        case .pending: return .pending
        case .userCancelled: return nil
        @unknown default: return .failed
        }
    }

    static func notice(for error: Error) -> Notice? {
        if let error = error as? StoreKitError {
            switch error {
            case .userCancelled: return nil
            case .networkError: return .offline
            case .notAvailableInStorefront, .notEntitled: return .notAllowed
            default: return .failed
            }
        }
        if let error = error as? Product.PurchaseError, case .purchaseNotAllowed = error { return .notAllowed }
        return isOffline(error) ? .offline : .failed
    }

    static func isOffline(_ error: Error) -> Bool {
        if case StoreKitError.networkError = error { return true }
        return (error as? URLError) != nil || (error as NSError).domain == NSURLErrorDomain
    }

    private func handleUpdate(_ result: VerificationResult<Transaction>) async {
        let transaction: Transaction
        let verified: Bool
        switch result {
        case .verified(let t): transaction = t; verified = true
        case .unverified(let t, _): transaction = t; verified = false
        }
        await transaction.finish()
        guard TipTier.productIDs.contains(transaction.productID), transaction.revocationDate == nil else { return }
        if isPresented, purchasingID == nil { notice = verified ? .thanks : .failed }
    }
}
