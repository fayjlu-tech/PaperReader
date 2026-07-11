import StoreKit

@MainActor
final class SubscriptionManager: ObservableObject {
    static let shared = SubscriptionManager()

    /// Must match the auto-renewable subscription product ID created in App
    /// Store Connect — set up by the user as a plan prerequisite.
    static let monthlyProductID = "com.heo.PaperReader.monthly"

    @Published private(set) var product: Product?
    @Published private(set) var isSubscribed = false
    @Published var errorMessage: String?
    @Published var isPurchasing = false

    private var updatesTask: Task<Void, Never>?

    private init() {
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                await self?.handle(update)
            }
        }
    }

    deinit {
        updatesTask?.cancel()
    }

    func loadProduct() async {
        do {
            let products = try await Product.products(for: [Self.monthlyProductID])
            product = products.first
        } catch {
            errorMessage = String(format: String(localized: "无法加载订阅商品：%@"), error.localizedDescription)
        }
    }

    func clearError() {
        errorMessage = nil
    }

    /// Checks StoreKit's local entitlement cache — call on launch so a
    /// previously-purchased subscription is recognized without re-purchasing.
    /// Entirely on-device: the app has no backend to verify against, and
    /// StoreKit 2's `VerificationResult` already covers signature checks.
    func refreshEntitlements() async {
        for await result in Transaction.currentEntitlements {
            await handle(result)
        }
    }

    func purchase() async {
        guard let product else { return }
        isPurchasing = true
        defer { isPurchasing = false }
        do {
            let result = try await product.purchase()
            switch result {
            case .success(let verification):
                await handle(verification)
            case .userCancelled:
                break
            case .pending:
                errorMessage = String(localized: "购买待处理（可能需要家长同意），完成后会自动生效")
            @unknown default:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restorePurchases() async {
        do {
            try await AppStore.sync()
            await refreshEntitlements()
        } catch {
            errorMessage = String(format: String(localized: "恢复购买失败：%@"), error.localizedDescription)
        }
    }

    private func handle(_ verification: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = verification else {
            // StoreKit couldn't verify this transaction's signature — ignore it.
            return
        }
        guard transaction.productID == Self.monthlyProductID else {
            await transaction.finish()
            return
        }
        let active = transaction.revocationDate == nil
            && (transaction.expirationDate.map { $0 > Date() } ?? true)
        if active {
            isSubscribed = true
            errorMessage = nil
        } else if transaction.revocationDate != nil {
            isSubscribed = false
        }
        await transaction.finish()
    }
}
