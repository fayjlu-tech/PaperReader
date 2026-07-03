import SwiftUI
import AuthenticationServices

struct SignInView: View {
    @ObservedObject private var auth = AuthManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 60))
                .foregroundStyle(.tint)

            VStack(spacing: 8) {
                Text("登录后可使用 AI 功能")
                    .font(.title3.bold())
                Text("摘要、翻译、提问需要登录账号并订阅会员，重排版阅读始终免费、无需登录。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            SignInWithAppleButton(.signIn) { request in
                request.requestedScopes = []
            } onCompletion: { _ in
                // actual handling happens in AuthManager via ASAuthorizationController,
                // SignInWithAppleButton just needs a request/completion to render correctly
            }
            .signInWithAppleButtonStyle(.black)
            .frame(height: 50)
            .padding(.horizontal, 32)
            .onTapGesture {
                auth.startSignIn()
            }

            if let error = auth.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.horizontal, 32)
            }

            Spacer()
            Spacer()
        }
        .onChange(of: auth.isSignedIn) { _, signedIn in
            if signedIn { dismiss() }
        }
    }
}
