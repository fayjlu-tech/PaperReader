import StoreKit

enum SubscriptionError: LocalizedError {
    case notSignedIn
    case backendRejected(Int)
    case noEntitlement

    var errorDescription: String? {
        switch self {
        case .notSignedIn: return "请先登录"
        case .backendRejected(let code): return "订阅验证失败（状态码 \(code)）"
        case .noEntitlement: return "没有找到有效的订阅记录"
        }
    }
}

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
            errorMessage = "无法加载订阅商品：\(error.localizedDescription)"
        }
    }

    func clearError() {
        errorMessage = nil
    }

    /// Checks StoreKit's local entitlement cache and re-syncs subscription
    /// status with the backend if one is found — call on launch so a
    /// previously-purchased subscription is recognized without re-purchasing.
    func refreshEntitlements() async {
        for await result in Transaction.currentEntitlements {
            await handle(result)
        }
    }

    func purchase() async {
        guard let product else { return }
        guard AuthManager.shared.isSignedIn else {
            errorMessage = SubscriptionError.notSignedIn.localizedDescription
            return
        }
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
                errorMessage = "购买待处理（可能需要家长同意），完成后会自动生效"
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
            errorMessage = "恢复购买失败：\(error.localizedDescription)"
        }
    }

    private func handle(_ verification: VerificationResult<Transaction>) async {
        guard case .verified(let transaction) = verification else {
            // StoreKit itself couldn't verify this transaction locally — don't
            // even bother sending it to the backend.
            return
        }
        await verifyWithBackend(jws: verification.jwsRepresentation)
        await transaction.finish()
    }

    private func verifyWithBackend(jws: String) async {
        guard let authHeader = AuthManager.shared.authorizationHeader else {
            errorMessage = SubscriptionError.notSignedIn.localizedDescription
            return
        }
        do {
            var request = URLRequest(url: URL(string: AppConfig.baseURL + "/subscription/verify")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["signed_transaction": jws])
            request.timeoutInterval = 30

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw SubscriptionError.backendRejected((response as? HTTPURLResponse)?.statusCode ?? -1)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let status = json["status"] as? String else {
                throw SubscriptionError.noEntitlement
            }
            isSubscribed = (status == "active")
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
