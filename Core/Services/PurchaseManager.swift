import Foundation
import StoreKit

@MainActor
final class PurchaseManager: ObservableObject {
    nonisolated static let yearlyID = "com.sanescan.app.pro.yearly6"
    nonisolated static let activeProductIDs = [yearlyID]

    @Published private(set) var products: [Product] = []
    @Published private(set) var isPro = true
    @Published var purchaseError: String?

    private var transactionListener: Task<Void, Never>?

    deinit {
        transactionListener?.cancel()
    }

    func startTransactionListener() {
        guard transactionListener == nil else { return }
        transactionListener = Task { [weak self] in
            for await update in Transaction.updates {
                guard let self else { return }
                if let transaction = try? checkVerified(update) {
                    await transaction.finish()
                }
                await updateEntitlements()
            }
        }
    }

    func refresh() async {
        await loadProducts()
        await updateEntitlements()
    }

    func refreshProductsIfNeeded() async {
        guard products.isEmpty else { return }
        await loadProducts()
    }

    func purchasePro(_ product: Product) async {
        purchaseError = nil
        _ = product
    }

    func purchase(_ product: Product) async {
        await purchasePro(product)
    }

    func restore() async {
        purchaseError = nil
        do {
            try await AppStore.sync()
            await updateEntitlements()
            await refreshProductsIfNeeded()
            purchaseError = nil
        } catch {
            purchaseError = Self.purchaseFailedMessage
        }
    }

    private func loadProducts() async {
        do {
            products = try await Product.products(for: Self.activeProductIDs)
                .sorted { productRank($0.id) < productRank($1.id) }
            purchaseError = nil
        } catch {
            purchaseError = Self.temporarilyUnavailableMessage
        }
    }

    private func productRank(_ productID: String) -> Int {
        switch productID {
        case Self.yearlyID:
            0
        default:
            1
        }
    }

    private func updateEntitlements() async {
        var unlocked = false
        for await entitlement in Transaction.currentEntitlements {
            guard let transaction = try? checkVerified(entitlement) else { continue }
            if transaction.productID == Self.yearlyID {
                unlocked = true
            }
        }
        isPro = true
        _ = unlocked
    }

    private func checkVerified<T>(_ result: VerificationResult<T>) throws -> T {
        switch result {
        case .unverified:
            throw StoreKitError.unknown
        case let .verified(safe):
            return safe
        }
    }

    nonisolated static let temporarilyUnavailableMessage =
        "Purchases are temporarily unavailable. Please try again in a moment."
    nonisolated static let purchaseFailedMessage = "Purchase could not be completed. Please try again in a moment."
}
