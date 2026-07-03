import AuthenticationServices
import SwiftUI
import UIKit

enum AuthError: LocalizedError {
    case noIdentityToken
    case backendRejected(Int)

    var errorDescription: String? {
        switch self {
        case .noIdentityToken: return "Apple 没有返回登录凭证，请重试"
        case .backendRejected(let code): return "登录验证失败（状态码 \(code)）"
        }
    }
}

@MainActor
final class AuthManager: NSObject, ObservableObject {
    static let shared = AuthManager()

    @Published private(set) var isSignedIn: Bool
    @Published var errorMessage: String?

    private static let tokenKey = "sessionToken"

    private var sessionToken: String? {
        get { KeychainStore.load(key: Self.tokenKey) }
        set {
            if let newValue {
                KeychainStore.save(newValue, key: Self.tokenKey)
            } else {
                KeychainStore.delete(key: Self.tokenKey)
            }
        }
    }

    override init() {
        isSignedIn = KeychainStore.load(key: Self.tokenKey) != nil
        super.init()
    }

    /// Authorization header value for authenticated backend calls, nil if signed out.
    var authorizationHeader: String? {
        sessionToken.map { "Bearer \($0)" }
    }

    func signOut() {
        sessionToken = nil
        isSignedIn = false
    }

    func startSignIn() {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = self
        controller.performRequests()
    }
}

extension AuthManager: ASAuthorizationControllerDelegate {
    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let identityToken = String(data: tokenData, encoding: .utf8) else {
            Task { @MainActor in self.errorMessage = AuthError.noIdentityToken.localizedDescription }
            return
        }
        Task { @MainActor in await self.exchangeWithBackend(identityToken: identityToken) }
    }

    nonisolated func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        let nsError = error as NSError
        // user cancelling the sheet is not a real error — don't surface it
        if nsError.code == ASAuthorizationError.canceled.rawValue { return }
        Task { @MainActor in self.errorMessage = error.localizedDescription }
    }

    private func exchangeWithBackend(identityToken: String) async {
        do {
            var request = URLRequest(url: URL(string: AppConfig.baseURL + "/auth/apple")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["identity_token": identityToken])
            request.timeoutInterval = 30

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw AuthError.backendRejected((response as? HTTPURLResponse)?.statusCode ?? -1)
            }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let token = json["token"] as? String else {
                throw AuthError.backendRejected(-1)
            }
            sessionToken = token
            isSignedIn = true
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

extension AuthManager: ASAuthorizationControllerPresentationContextProviding {
    nonisolated func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes
                .compactMap { ($0 as? UIWindowScene)?.keyWindow }
                .first ?? ASPresentationAnchor()
        }
    }
}
