import SwiftUI
import StoreKit

struct PaywallView: View {
    @ObservedObject private var subscriptions = SubscriptionManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                Spacer()

                Image(systemName: "sparkles")
                    .font(.system(size: 50))
                    .foregroundStyle(.tint)

                VStack(spacing: 8) {
                    Text("订阅解锁 AI 功能")
                        .font(.title2.bold())
                    Text("摘要、翻译、向 AI 提问需要订阅会员。重排版阅读始终免费。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }

                if let product = subscriptions.product {
                    VStack(spacing: 12) {
                        Text(product.displayPrice + " / 月")
                            .font(.title3.bold())

                        Button {
                            Task { await subscriptions.purchase() }
                        } label: {
                            if subscriptions.isPurchasing {
                                ProgressView().frame(maxWidth: .infinity)
                            } else {
                                Text("订阅").frame(maxWidth: .infinity)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(subscriptions.isPurchasing)
                    }
                    .padding(.horizontal, 32)
                } else {
                    ProgressView()
                }

                Button("恢复购买") {
                    Task { await subscriptions.restorePurchases() }
                }
                .font(.footnote)

                if let error = subscriptions.errorMessage {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 32)
                }

                Spacer()
                Spacer()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
        }
        .task {
            subscriptions.clearError()
            await subscriptions.loadProduct()
        }
        .onChange(of: subscriptions.isSubscribed) { _, subscribed in
            if subscribed { dismiss() }
        }
    }
}
