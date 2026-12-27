// SPDX-License-Identifier: Apache-2.0
import XCTest
import StoreKit
import StoreKitTest
@testable import EMALightning

/// Tip jar against the local StoreKit configuration (`StoreKit/EMALightning.storekit`) in the simulator.
/// No App Store or sandbox account is involved; this is not a real-purchase or physical-device result.
@MainActor
final class TipJarStoreKitTests: XCTestCase {
    private static let configuration = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("StoreKit/EMALightning.storekit")
    private var session: SKTestSession!

    override func setUp() async throws {
        session = try SKTestSession(contentsOf: Self.configuration)
        session.resetToDefaultState()
        session.disableDialogs = true
        session.clearTransactions()
    }

    override func tearDown() async throws {
        session?.clearTransactions()
        session = nil
    }

    private func loadedStore() async throws -> TipJarStore {
        let store = TipJarStore()
        await store.loadProducts()
        XCTAssertEqual(store.loadState, .loaded)
        return store
    }

    func testAllThreeTipsLoadWithStoreKitPricesAndAreConsumable() async throws {
        let store = try await loadedStore()
        XCTAssertEqual(Set(store.products.keys), Set(TipTier.productIDs))
        for tier in TipTier.all {
            let product = try XCTUnwrap(store.product(for: tier), tier.id)
            XCTAssertEqual(product.type, .consumable)
            XCTAssertFalse(product.displayPrice.isEmpty)
            print("TIPJAR-PRICE \(tier.id) \(product.displayPrice)")
        }
        // The configuration ships exactly the identifiers the app requests.
        XCTAssertEqual(TipTier.productIDs, ["com.ekatech.emalightning.tip.small", "com.ekatech.emalightning.tip.medium", "com.ekatech.emalightning.tip.large"])
    }

    func testEveryTipCanBeBoughtRepeatedlyAndEveryTransactionIsFinished() async throws {
        let store = try await loadedStore()
        for tier in TipTier.all {
            let product = try XCTUnwrap(store.product(for: tier))
            for _ in 0..<2 {
                await store.purchase(product)
                XCTAssertEqual(store.notice, .thanks, tier.id)
                XCTAssertNil(store.purchasingID)
            }
        }
        let transactions = try session.allTransactions()
        XCTAssertEqual(transactions.count, 6)
        for tier in TipTier.all { XCTAssertEqual(transactions.filter { $0.productIdentifier == tier.id }.count, 2) }
        var unfinished = 0
        for await _ in Transaction.unfinished { unfinished += 1 }
        XCTAssertEqual(unfinished, 0, "every tip transaction must be finished")
        print("TIPJAR-REPEAT purchases=\(transactions.count) unfinished=\(unfinished)")
    }

    func testAskToBuyIsPendingThenFinishedByTheListener() async throws {
        let store = try await loadedStore()
        store.startTransactionListener()
        store.isPresented = true
        try await Task.sleep(nanoseconds: 1_000_000_000)   // let the listener start iterating before the purchase
        session.askToBuyEnabled = true
        let product = try XCTUnwrap(store.product(for: TipTier.all[0]))
        await store.purchase(product)
        XCTAssertEqual(store.notice, .pending)
        let pending = try XCTUnwrap(session.allTransactions().first)
        try session.approveAskToBuyTransaction(identifier: pending.identifier)
        // The approved transaction arrives through Transaction.updates; the listener finishes it and thanks the open sheet.
        for _ in 0..<300 where store.notice != .thanks { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(store.notice, .thanks)
        var unfinished = 0
        for await _ in Transaction.unfinished { unfinished += 1 }
        XCTAssertEqual(unfinished, 0)
    }

    func testFailedTransactionShowsAFailureAndLeavesNothingCharged() async throws {
        let store = try await loadedStore()
        session.failTransactionsEnabled = true
        let product = try XCTUnwrap(store.product(for: TipTier.all[1]))
        await store.purchase(product)
        XCTAssertNotNil(store.notice)
        XCTAssertNotEqual(store.notice, .thanks)
        XCTAssertNil(store.purchasingID)
        print("TIPJAR-FAIL notice=\(String(describing: store.notice))")
    }

    func testRepeatedTapsStartOnlyOnePurchase() async throws {
        let store = try await loadedStore()
        let product = try XCTUnwrap(store.product(for: TipTier.all[2]))
        let calls = CallCounter()
        let gate = AsyncStream<Void>.makeStream()
        let first = Task { await store.purchase(product) { _ in calls.value += 1; for await _ in gate.stream { break }; return .userCancelled } }
        while store.purchasingID == nil { await Task.yield() }
        // Second and third taps while the first purchase is in flight, on the same and on another product.
        await store.purchase(product) { _ in calls.value += 1; return .userCancelled }
        let other = try XCTUnwrap(store.product(for: TipTier.all[0]))
        await store.purchase(other) { _ in calls.value += 1; return .userCancelled }
        XCTAssertEqual(calls.value, 1)
        gate.continuation.yield(); gate.continuation.finish()
        await first.value
        XCTAssertNil(store.purchasingID)
        XCTAssertNil(store.notice, "a cancelled purchase shows nothing")
    }

    func testCancellationAndErrorsMapToCalmNotices() {
        XCTAssertNil(TipJarStore.notice(for: StoreKitError.userCancelled))
        XCTAssertEqual(TipJarStore.notice(for: StoreKitError.networkError(URLError(.notConnectedToInternet))), .offline)
        XCTAssertEqual(TipJarStore.notice(for: URLError(.notConnectedToInternet)), .offline)
        XCTAssertEqual(TipJarStore.notice(for: Product.PurchaseError.purchaseNotAllowed), .notAllowed)
        XCTAssertEqual(TipJarStore.notice(for: StoreKitError.unknown), .failed)
    }

    func testOfflineAndMissingProductsShowNoPriceAndNoButton() async {
        let offline = TipJarStore(loader: { _ in throw URLError(.notConnectedToInternet) })
        await offline.loadProducts()
        XCTAssertEqual(offline.loadState, .failed(.offline))
        XCTAssertTrue(offline.products.isEmpty)

        let empty = TipJarStore(loader: { _ in [] })
        await empty.loadProducts()
        XCTAssertEqual(empty.loadState, .failed(.unavailable))

        let storeKitDown = TipJarStore(loader: { _ in throw StoreKitError.systemError(NSError(domain: "test", code: 1)) })
        await storeKitDown.loadProducts()
        XCTAssertEqual(storeKitDown.loadState, .failed(.unavailable))
        XCTAssertTrue(TipTier.all.allSatisfy { storeKitDown.product(for: $0) == nil })
    }

    /// An App Store that does not answer must not leave the sheet waiting for ever; the answer still counts when it comes.
    func testAnAppStoreThatDoesNotAnswerIsSaidAndALateAnswerCounts() async throws {
        let store = TipJarStore(patience: .milliseconds(200), loader: { ids in
            try await Task.sleep(for: .milliseconds(1500))
            return try await Product.products(for: ids)
        })
        let loading = Task { await store.loadProducts() }
        try await Task.sleep(for: .milliseconds(700))
        XCTAssertEqual(store.loadState, .failed(.unavailable))
        await loading.value
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.products.count, 3)
    }

    func testRetryAfterAFailedLoadRecovers() async throws {
        var fail = true
        let store = TipJarStore(loader: { ids in
            if fail { throw URLError(.notConnectedToInternet) }
            return try await Product.products(for: ids)
        })
        await store.loadProducts()
        XCTAssertEqual(store.loadState, .failed(.offline))
        fail = false
        await store.loadProducts()
        XCTAssertEqual(store.loadState, .loaded)
        XCTAssertEqual(store.products.count, 3)
    }
}

/// Touched only from the main actor in this test.
private final class CallCounter: @unchecked Sendable { var value = 0 }
